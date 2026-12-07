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

import '../epub/quality.dart';

class NovelInfo {
  final int id;
  final String title;
  final String author;
  final String status;
  final List<String> tags;
  final String? publisher;
  final String? description;
  final String? coverUrl;
  final List<VolumeInfo> volumes;

  const NovelInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.status,
    required this.tags,
    required this.publisher,
    required this.description,
    required this.coverUrl,
    required this.volumes,
  });
}

class VolumeInfo {
  final String name;
  final int chapterCount;

  /// Fingerprint of the chapter list; changes when chapters are added,
  /// renamed or relinked, which is how "updated" volumes are detected.
  final String key;

  /// Whether the catalog lists an illustration chapter for the volume.
  final bool hasIllustrations;

  const VolumeInfo(
    this.name,
    this.chapterCount,
    this.key, {
    this.hasIllustrations = false,
  });
}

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
