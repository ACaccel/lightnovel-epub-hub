// The only file allowed to import bili_novel_packer. Everything else talks to
// upstream through the plain data types below, so an upstream API change can
// only break this file (and does so at compile time).
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bili_novel_packer/light_novel/base/light_novel_model.dart'
    as up;
import 'package:bili_novel_packer/light_novel/base/light_novel_source.dart'
    as up;
import 'package:bili_novel_packer/light_novel/bili_novel/bili_novel_source.dart'
    as up;
import 'package:bili_novel_packer/novel_packer.dart' as up;
import 'package:bili_novel_packer/pack_option.dart' as up;
import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import '../engines/protocol.dart';
import '../epub/quality.dart';

/// Progress callbacks fired while packing.
class PackProgress {
  final void Function(String chapterName)? onChapter;
  final void Function()? onImage;
  const PackProgress({this.onChapter, this.onImage});
}

/// Thin facade over upstream's BiliNovelSource and NovelPacker.
class UpstreamClient {
  final up.BiliNovelSource _source = up.BiliNovelSource();

  /// Fetches book metadata and the volume catalog in parallel.
  ///
  /// Each lookup uses two fresh sources, each with its own rate limiter, so it
  /// never waits behind upstream's 4 s request gap. That is two page loads per
  /// user click, like a browser; bulk chapter downloads in jobs stay limited.
  Future<NovelInfo> fetchNovel(int bookId) async {
    final pageSource = up.BiliNovelSource();
    final catalogSource = up.BiliNovelSource();
    // The catalog request only needs the id; the real novel is attached after.
    final stub = up.Novel()..id = '$bookId';
    final up.Novel novel;
    final up.Catalog catalog;
    try {
      (novel, catalog) = await (
        pageSource.getNovel('${pageSource.sourceUrl}/novel/$bookId.html'),
        catalogSource.getNovelCatalog(stub),
      ).wait;
    } on ParallelWaitError<
      (up.Novel?, up.Catalog?),
      (AsyncError?, AsyncError?)
    > catch (e) {
      final error = (e.errors.$1 ?? e.errors.$2)!;
      Error.throwWithStackTrace(error.error, error.stackTrace);
    }
    catalog.novel = novel;
    return NovelInfo(
      id: bookId,
      title: novel.title,
      author: novel.author,
      status: novel.status,
      tags: novel.tags ?? const [],
      publisher: novel.publisher,
      description: novel.description,
      coverUrl: novel.coverUrl,
      volumes: [
        for (final v in catalog.volumes)
          VolumeInfo(
            _volumeName(v),
            v.chapters.length,
            _volumeKey(v),
            hasIllustrations: v.chapters.any(
              (c) => isIllustrationChapter(c.chapterName),
            ),
          ),
      ],
    );
  }

  /// Packs the selected volumes into EPUB files under the current working
  /// directory (upstream decides the relative file names).
  Future<void> pack({
    required int bookId,
    required List<String> volumeNames,
    required bool merge,
    PackProgress progress = const PackProgress(),
    void Function(String volumeName)? onVolumeStart,
    void Function(List<String> volumeNames)? onOutputDone,
  }) async {
    final (novel, catalog) = await _load(bookId);
    final selected = [
      for (final v in catalog.volumes)
        if (volumeNames.contains(_volumeName(v))) v,
    ];
    final missing = volumeNames
        .where((n) => !selected.any((v) => _volumeName(v) == n))
        .toList();
    if (missing.isNotEmpty) {
      throw StateError('找不到分卷：${missing.join('、')}');
    }
    final source = _ProgressSource(_source, progress);
    final packer = up.NovelPacker(source);
    final option = up.PackOption.all(
      // Site chapter bodies carry no heading, so always add one.
      addChapterTitle: true,
      selectedVolumes: selected,
    );
    if (merge && selected.length > 1) {
      onVolumeStart?.call(novel.title);
      await packer.packCombine(source: source, novel: novel, option: option);
      onOutputDone?.call([for (final v in selected) _volumeName(v)]);
    } else {
      for (final v in selected) {
        onVolumeStart?.call(_volumeName(v));
        await packer.packVolume(source: source, volume: v, option: option);
        onOutputDone?.call([_volumeName(v)]);
      }
    }
  }

  /// Samples [volumeNames] before a download (engine `inspect`): one page
  /// per volume, the illustration chapter's first page or else the first
  /// chapter's, plus up to [checkImages] image liveness checks. Pages are
  /// fetched directly, without following further pages or restoring the
  /// paragraph order, at no more than upstream's request rate.
  Stream<VolumeInspection> inspect(
    int bookId,
    List<String> volumeNames, {
    int checkImages = 1,
    http.Client? client,
  }) async* {
    final web = client ?? http.Client();
    final pages = _Pacer(_textGap);
    final images = _Pacer(_imageGap);
    try {
      final stub = up.Novel()..id = '$bookId';
      final catalog = await _source.getNovelCatalog(stub);
      pages.mark();
      // Only an unnamed (single) volume needs the book page, for its title.
      if (catalog.volumes.any((v) => v.volumeName.isEmpty)) {
        await pages.wait();
        catalog.novel = await _source.getNovel(
          '${_source.sourceUrl}/novel/$bookId.html',
        );
      }
      final byName = {for (final v in catalog.volumes) _volumeName(v): v};
      for (final name in volumeNames) {
        final volume = byName[name];
        if (volume == null) {
          yield VolumeInspection(volume: name, error: '找不到這一卷');
          continue;
        }
        try {
          yield await _inspectVolume(
            volume,
            name,
            checkImages,
            web,
            pages,
            images,
          );
        } on _RateLimited {
          rethrow;
        } catch (e) {
          yield VolumeInspection(volume: name, error: '$e');
        }
      }
    } finally {
      if (client == null) web.close();
    }
  }

  Future<VolumeInspection> _inspectVolume(
    up.Volume volume,
    String name,
    int checkImages,
    http.Client client,
    _Pacer pages,
    _Pacer images,
  ) async {
    final illustration = volume.chapters
        .where((c) => isIllustrationChapter(c.chapterName))
        .firstOrNull;
    final chapter = illustration ?? volume.chapters.firstOrNull;
    final url = chapter?.chapterUrl;
    if (chapter == null || url == null || url.isEmpty) {
      throw StateError('這一卷沒有可讀取的章節網址');
    }
    await pages.wait();
    final sample = parseBiliChapterPage(await _getText(client, url));
    var dead = 0;
    final checked = sample.images.take(checkImages).toList();
    for (final img in checked) {
      await images.wait();
      if (!await _imageAlive(client, img)) dead++;
    }
    return VolumeInspection(
      volume: name,
      creditLines: sample.creditLines,
      illustrations: illustration == null ? null : sample.images.length,
      illustrationsPartial: illustration != null && sample.hasNextPage,
      imagesChecked: checked.length,
      imagesDead: dead,
      sampleChars: illustration == null ? sample.textChars : null,
    );
  }

  static Map<String, String> get _headers => {
    'Accept-Language': 'zh-CN,zh;q=0.9',
    'Cookie': 'night=0',
    'Referer': up.BiliNovelSource.baseUrl,
    'User-Agent': up.BiliNovelSource.userAgent,
  };

  static Future<String> _getText(http.Client client, String url) async {
    final res = await client
        .get(Uri.parse(url), headers: _headers)
        .timeout(const Duration(seconds: 30));
    if (res.statusCode == 429) throw _RateLimited();
    if (res.statusCode != 200) {
      throw StateError('HTTP ${res.statusCode}: $url');
    }
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// HEAD is enough: the image host answers 200 without a body length.
  static Future<bool> _imageAlive(http.Client client, String url) async {
    try {
      final res = await client
          .head(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 429) throw _RateLimited();
      return res.statusCode >= 200 && res.statusCode < 400;
    } on _RateLimited {
      rethrow;
    } catch (_) {
      return false;
    }
  }

  // Upstream's own pacing: 15 text and 10 image requests a minute.
  static const _textGap = Duration(seconds: 4);
  static const _imageGap = Duration(seconds: 6);

  Future<(up.Novel, up.Catalog)> _load(int bookId) async {
    final novel = await _source.getNovel(
      '${_source.sourceUrl}/novel/$bookId.html',
    );
    final catalog = await _source.getNovelCatalog(novel);
    return (novel, catalog);
  }

  // Upstream uses an empty name for single-volume books.
  static String _volumeName(up.Volume v) =>
      v.volumeName.isEmpty ? v.catalog.novel.title : v.volumeName;

  static String _volumeKey(up.Volume v) {
    final parts = [
      for (final c in v.chapters) '${c.chapterName}\u0000${c.chapterUrl ?? ''}',
    ];
    return sha1.convert(utf8.encode(parts.join('\n'))).toString();
  }
}

/// What one chapter page shows before a download.
class BiliPageSample {
  /// Lines crediting a repost source ("台版 转自 轻之国度").
  final List<String> creditLines;

  /// Absolute image URLs, in page order.
  final List<String> images;

  /// Characters of text, whitespace excluded.
  final int textChars;

  /// The chapter continues on another page.
  final bool hasNextPage;

  const BiliPageSample(
    this.creditLines,
    this.images,
    this.textChars, {
    this.hasNextPage = false,
  });
}

final _creditLine = RegExp(r'[转轉]自');
final _obfuscatedTag = RegExp(r'^[a-z]\d{4}$');

/// Reads one bilinovel chapter page the way upstream does (`#acontent` or
/// `.bcontent`, minus ads and decoy elements), without restoring the
/// paragraph order: credits are whole lines, so their order does not matter.
BiliPageSample parseBiliChapterPage(String markup) {
  final doc = html.parse(markup);
  final content =
      doc.querySelector('#acontent') ?? doc.querySelector('.bcontent');
  if (content == null) throw const FormatException('章節頁面缺少正文');
  for (final e in content.querySelectorAll(
    'div, ins, figure, fig, script, .tp, .bd',
  )) {
    e.remove();
  }
  for (final e in content.querySelectorAll('*')) {
    if (_obfuscatedTag.hasMatch(e.localName ?? '')) e.remove();
  }
  final paragraphs = content.querySelectorAll('p');
  final lines = [
    for (final t
        in paragraphs.isEmpty
            ? content.text.split('\n')
            : paragraphs.map((p) => p.text))
      if (t.trim() case final line when line.isNotEmpty) line,
  ];
  final base = up.BiliNovelSource.baseUrl;
  final images = <String>[];
  for (final img in content.querySelectorAll('img')) {
    var src = (img.attributes['data-src'] ?? img.attributes['src'] ?? '')
        .trim();
    if (src.isEmpty || src.startsWith('data:')) continue;
    if (src.startsWith('//')) src = 'https:$src';
    if (!src.startsWith('http')) {
      src = '$base/${src.startsWith('/') ? src.substring(1) : src}';
    }
    if (!images.contains(src)) images.add(src);
  }
  return BiliPageSample(
    [
      for (final l in lines)
        if (_creditLine.hasMatch(l)) l,
    ],
    images,
    lines.fold(0, (n, l) => n + l.replaceAll(RegExp(r'\s'), '').length),
    hasNextPage: const {
      '下一页',
      '下一頁',
    }.contains(doc.querySelector('#footlink a.nextlink')?.text.trim()),
  );
}

class _RateLimited implements Exception {
  @override
  String toString() => '嗶哩輕小說限制請求頻率（HTTP 429），請稍後再試';
}

/// Keeps at least [gap] between consecutive requests of one kind.
class _Pacer {
  final Duration gap;
  final Stopwatch _clock = Stopwatch();
  _Pacer(this.gap);

  void mark() => _clock
    ..reset()
    ..start();

  Future<void> wait() async {
    if (_clock.isRunning) {
      final left = gap - _clock.elapsed;
      if (left > Duration.zero) await Future<void>.delayed(left);
    }
    mark();
  }
}

/// Decorator that reports progress without changing upstream behaviour.
class _ProgressSource implements up.LightNovelSource {
  final up.LightNovelSource _inner;
  final PackProgress _progress;

  _ProgressSource(this._inner, this._progress);

  @override
  String get name => _inner.name;

  @override
  String get sourceUrl => _inner.sourceUrl;

  @override
  bool supportUrl(String url) => _inner.supportUrl(url);

  @override
  Future<up.Novel> getNovel(String url) => _inner.getNovel(url);

  @override
  Future<up.Catalog> getNovelCatalog(up.Novel novel) =>
      _inner.getNovelCatalog(novel);

  @override
  Future<Document> getNovelChapter(up.Chapter chapter) async {
    final doc = await _inner.getNovelChapter(chapter);
    _progress.onChapter?.call(chapter.chapterName);
    return doc;
  }

  @override
  Future<Uint8List> getImage(String url) async {
    final data = await _inner.getImage(url);
    _progress.onImage?.call();
    return data;
  }
}
