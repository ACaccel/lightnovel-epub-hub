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
        _catalogOf(catalogSource, stub),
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
  ///
  /// [onTotal] gets the chapter count of the selected volumes once the
  /// catalog is read, so a download reads the book page and catalog only
  /// once, at upstream's pace.
  Future<void> pack({
    required int bookId,
    required List<String> volumeNames,
    required bool merge,
    void Function(int chapters)? onTotal,
    void Function(String volumeName)? onVolumeStart,
    void Function(String chapterName)? onChapter,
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
    onTotal?.call(selected.fold(0, (n, v) => n + v.chapters.length));
    final web = http.Client();
    final source = _ProgressSource(
      _source,
      onChapter,
      pageTitle: (url) async {
        await _titlePages.wait();
        return parseBiliPageTitle(await _getText(web, url));
      },
    );
    final packer = up.NovelPacker(source);
    final option = up.PackOption.all(
      // Site chapter bodies carry no heading, so always add one.
      addChapterTitle: true,
      selectedVolumes: selected,
    );
    try {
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
    } finally {
      web.close();
    }
  }

  /// Extra title lookups for masked chapter names, paced like upstream.
  final _Pacer _titlePages = _Pacer(_textGap);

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
      final catalog = await _catalogOf(_source, stub);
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
          yield VolumeInspection(volume: name, error: errorText(e));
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
    if (chapter == null) throw StateError('這一卷沒有章節');
    var url = chapter.chapterUrl;
    if (url == null || url.isEmpty) {
      // The catalog leaves some chapters (often a new volume's illustration
      // page) without a link; recover it from a neighbour, like upstream.
      final chapters = [for (final v in volume.catalog.volumes) ...v.chapters];
      url = await recoverChapterUrl(
        [for (final c in chapters) c.chapterUrl],
        chapters.indexOf(chapter),
        (u) async {
          await pages.wait();
          return _getText(client, u);
        },
      );
      if (url == null) throw StateError('這一卷沒有可讀取的章節網址');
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
      // Without an illustration chapter, pictures on the sampled text page
      // still show the volume has some: at least that many.
      illustrations: illustration != null
          ? sample.images.length
          : sample.images.isEmpty
          ? null
          : sample.images.length,
      illustrationsPartial:
          (illustration != null && sample.hasNextPage) ||
          (illustration == null && sample.images.isNotEmpty),
      imagesChecked: checked.length,
      imagesDead: dead,
      sampleChars: illustration == null ? sample.textChars : null,
    );
  }

  // Without Accept, the site answers every request after the first with a
  // cut-off page ("內容加載失敗"); upstream sends the same headers.
  static Map<String, String> get _headers => {
    'Accept': '*/*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
    'Cookie': 'night=0',
    'Referer': up.BiliNovelSource.baseUrl,
    'User-Agent': up.BiliNovelSource.userAgent,
  };

  static Future<String> _getText(http.Client client, String url) async {
    final res = await client
        .get(Uri.parse(url), headers: _headers)
        .timeout(const Duration(seconds: 30));
    if (res.statusCode == 429) throw const _RateLimited();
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
      if (res.statusCode == 429) throw const _RateLimited();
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
    final catalog = await _catalogOf(_source, novel);
    return (novel, catalog);
  }

  /// Upstream's catalog, or for a catalog page without volume lists (some
  /// original web novels list their chapters directly, which upstream
  /// reports as an empty catalog) one read here the same way.
  static Future<up.Catalog> _catalogOf(
    up.BiliNovelSource source,
    up.Novel novel,
  ) async {
    try {
      return await source.getNovelCatalog(novel);
    } catch (e) {
      if ('$e' != '目录获取为空') rethrow;
      final web = http.Client();
      try {
        final markup = await _getText(
          web,
          '${up.BiliNovelSource.baseUrl}/novel/${novel.id}/catalog',
        );
        final volumes =
            parseFlatCatalog(markup) ?? (throw StateError('這本書的目錄沒有章節'));
        final catalog = up.Catalog(novel);
        for (final v in volumes) {
          final volume = up.Volume(v.name, catalog);
          volume.chapters.addAll([
            for (final c in v.chapters) up.Chapter(c.name, c.url, volume),
          ]);
          catalog.volumes.add(volume);
        }
        return catalog;
      } finally {
        web.close();
      }
    }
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
  /// Lines that may credit the edition, a repost source or a translator
  /// ("台版 转自 轻之国度", "翻译：…"); the server decides which do.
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

final _creditLine = RegExp(r'[转轉][自载載]|[台臺]版|[网網][译譯]|翻[译譯]');
final _obfuscatedTag = RegExp(r'^[a-z]\d{4}$');

/// Reads one bilinovel chapter page the way upstream does (`#acontent` or
/// `.bcontent`, minus ads and decoy elements), without restoring the
/// paragraph order: credits are whole lines, so their order does not matter.
BiliPageSample parseBiliChapterPage(String markup) {
  final doc = html.parse(markup);
  final content =
      doc.querySelector('#acontent') ?? doc.querySelector('.bcontent');
  if (content == null) throw const FormatException('章節頁面缺少正文');
  // The site's message for a refused page; reading it as a volume without
  // illustrations would be wrong, so it is an error to retry later.
  if (RegExp('內容加載失敗|内容加载失败').hasMatch(content.text)) {
    throw const FormatException('網站只回傳部分內容，請稍後重試');
  }
  // The illustration page shows a few pictures and hides the rest of the
  // volume's in a div. They are real illustrations (the download places them
  // in the text chapters), so they must survive the removal of decoy divs.
  for (final hidden in content.querySelectorAll('#hidden-images')) {
    for (final child in hidden.nodes.toList()) {
      hidden.parentNode!.insertBefore(child, hidden);
    }
    hidden.remove();
  }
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

/// One volume of a catalog page: its name (empty for a book without
/// volumes, as upstream models single-volume books) and its chapters, with
/// absolute URLs or null where the page gives none.
typedef CatalogVolume = ({
  String name,
  List<({String name, String? url})> chapters,
});

/// Reads a catalog page whose chapters are not inside volume lists: in page
/// order, a `chapter-bar` item starts a volume and `jsChapter` items are its
/// chapters; without any bar the book is one unnamed volume. Returns null
/// when the page lists no chapter.
List<CatalogVolume>? parseFlatCatalog(String markup) {
  final items = html.parse(markup).querySelectorAll('#volumes li');
  if (!items.any((li) => li.classes.contains('jsChapter'))) return null;
  final base = up.BiliNovelSource.baseUrl;
  final volumes = <CatalogVolume>[
    if (!items.any((li) => li.classes.contains('chapter-bar')))
      (name: '', chapters: []),
  ];
  for (final li in items) {
    if (li.classes.contains('chapter-bar')) {
      volumes.add((name: li.text.trim(), chapters: []));
    } else if (li.classes.contains('jsChapter') && volumes.isNotEmpty) {
      final link = li.querySelector('a');
      if (link == null) continue;
      final href = link.attributes['href'];
      volumes.last.chapters.add((
        name: link.text.trim(),
        url: href == null || href.contains('javascript') ? null : '$base$href',
      ));
    }
  }
  return volumes;
}

/// Footer links of a bilinovel chapter page, as absolute URLs.
class BiliPageLinks {
  final String? prevPage, nextPage, prevChapter, nextChapter;
  const BiliPageLinks({
    this.prevPage,
    this.nextPage,
    this.prevChapter,
    this.nextChapter,
  });
}

final _pageUrls = RegExp("url_previous:'(.*?)',url_next:'(.*?)'");

/// Reads a chapter page's previous and next links the way upstream does: the
/// URLs come from a script, the footer text tells a page from a chapter.
BiliPageLinks parseBiliPageLinks(String markup) {
  final doc = html.parse(markup);
  final match = _pageUrls.firstMatch(markup);
  final base = up.BiliNovelSource.baseUrl;

  /// (page URL, chapter URL) of one footer link; the catalog link is neither.
  (String?, String?) classify(String link, int group, Set<String> pageTexts) {
    final text = doc.querySelector('#footlink $link')?.text.trim();
    final path = match?.group(group);
    if (text == null || path == null || path.isEmpty) return (null, null);
    if (pageTexts.contains(text)) return ('$base$path', null);
    if (const {'返回目录', '返回目錄'}.contains(text)) return (null, null);
    return (null, '$base$path');
  }

  final (prevPage, prevChapter) = classify('a.prevlink', 1, const {
    '上一页',
    '上一頁',
  });
  final (nextPage, nextChapter) = classify('a.nextlink', 2, const {
    '下一页',
    '下一頁',
  });
  return BiliPageLinks(
    prevPage: prevPage,
    nextPage: nextPage,
    prevChapter: prevChapter,
    nextChapter: nextChapter,
  );
}

/// Finds the URL of the chapter at [index] when the catalog lists it without
/// one ([urls] are the catalog's chapter URLs across all volumes, in order):
/// the next chapter's "previous chapter" link, or else the "next chapter"
/// link on the last page of the previous chapter. [fetch] loads a page.
Future<String?> recoverChapterUrl(
  List<String?> urls,
  int index,
  Future<String> Function(String url) fetch, {
  int maxPages = 20,
}) async {
  bool known(int i) =>
      i >= 0 && i < urls.length && (urls[i]?.isNotEmpty ?? false);
  if (known(index + 1)) {
    final links = parseBiliPageLinks(await fetch(urls[index + 1]!));
    if (links.prevChapter != null) return links.prevChapter;
  }
  if (known(index - 1)) {
    String? page = urls[index - 1];
    for (var i = 0; i < maxPages && page != null; i++) {
      final links = parseBiliPageLinks(await fetch(page));
      if (links.nextPage == null) return links.nextChapter;
      page = links.nextPage;
    }
  }
  return null;
}

/// The protocol error code of a failure raised by [UpstreamClient], or null
/// when it has none.
///
/// Requests made in this file are typed ([_RateLimited]). Upstream's own
/// requests fail with a Dio exception that names the HTTP status only in its
/// text ("… has a status code of 429 …"), so that wording is read here,
/// beside everything else that depends on upstream.
String? upstreamErrorCode(Object error) {
  if (error is EngineException) return error.code;
  return _upstreamStatus429.hasMatch('$error') ? rateLimitedCode : null;
}

final _upstreamStatus429 = RegExp(r'\bstatus code of 429\b');

/// The site answered HTTP 429; the engine reports it with the protocol's
/// rate-limit code.
class _RateLimited extends EngineException {
  const _RateLimited()
    : super('嗶哩輕小說限制請求頻率（HTTP 429），請稍後再試', code: rateLimitedCode);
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

/// The chapter heading of a bilinovel chapter page (`#atitle`).
String? parseBiliPageTitle(String markup) =>
    html.parse(markup).querySelector('#atitle')?.text.trim();

// bilinovel masks some characters: its catalog writes a letter for them and
// the chapter page a 〇. Only pairs confirmed against unmasked pages are
// listed; any other letter is left as it is.
const _maskedLetters = {'S': '色', 'Q': '情', 'N': '女', 'M': '美', 'T': '脱'};

final _letterNextToHan = RegExp(
  r'[A-Z](?=\p{Script=Han})|(?<=\p{Script=Han})[A-Z]',
  unicode: true,
);

/// Whether a chapter name may hold a masked character (a capital letter
/// touching a Chinese character), so its page title is worth checking.
bool mayBeMaskedTitle(String name) => _letterNextToHan.hasMatch(name);

/// Restores masked characters in [catalogName] where [pageTitle], the same
/// name as the chapter page shows it, has a 〇. Letters the page shows as
/// letters are real ("N之国") and stay. Returns [catalogName] when the two
/// do not line up character for character.
String restoreMaskedTitle(String catalogName, String pageTitle) {
  final catalog = catalogName.runes.toList();
  final page = pageTitle.runes.toList();
  if (catalog.length != page.length) return catalogName;
  final mask = '〇'.runes.single;
  final out = StringBuffer();
  for (var i = 0; i < page.length; i++) {
    if (page[i] != mask) {
      out.writeCharCode(page[i]);
      continue;
    }
    final letter = String.fromCharCode(catalog[i]);
    out.write(_maskedLetters[letter] ?? letter);
  }
  return out.toString();
}

/// Decorator that reports progress without changing upstream behaviour.
class _ProgressSource implements up.LightNovelSource {
  final up.LightNovelSource _inner;
  final void Function(String chapterName)? _onChapter;

  /// Reads a chapter page's own title; used only for masked names.
  final Future<String?> Function(String url) _pageTitle;

  _ProgressSource(
    this._inner,
    this._onChapter, {
    required Future<String?> Function(String url) pageTitle,
  }) : _pageTitle = pageTitle;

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
    // Upstream takes the page's title unless it has a 〇, so a name that still
    // has a letter next to Chinese text may be masked.
    final url = chapter.chapterUrl;
    if (url != null && mayBeMaskedTitle(chapter.chapterName)) {
      try {
        final title = await _pageTitle(url);
        if (title != null) {
          chapter.chapterName = restoreMaskedTitle(chapter.chapterName, title);
        }
      } catch (_) {
        // Including a rate limit: the catalog name is still usable, so the
        // download goes on with that heading masked.
      }
    }
    _onChapter?.call(chapter.chapterName);
    return doc;
  }

  @override
  Future<Uint8List> getImage(String url) => _inner.getImage(url);
}
