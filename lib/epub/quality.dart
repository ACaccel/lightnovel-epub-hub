import 'dart:convert';

import 'package:archive/archive.dart';

/// Which translation a volume's repost credit names.
///
/// The site reposts community uploads and keeps their credit line, e.g.
/// "臺版 轉自 輕之國度" or "網譯web版 轉自 百度貼吧"; that line is the only
/// reliable signal of the edition.
enum Edition {
  /// Text of the official Taiwanese release.
  taiwan('tw', '台版'),

  /// Fan translation of the published (bunko) edition.
  fan('fan', '網譯'),

  /// Fan translation of the web serial, which differs from the bunko text
  /// and normally has no illustrations.
  web('web', 'web版');

  final String code;

  /// Short name used in library file names.
  final String label;
  const Edition(this.code, this.label);
}

/// Quality signals of one downloaded EPUB.
class VolumeQuality {
  /// Editions named by credit lines, in order of first appearance; empty
  /// when the file has no recognised credit line.
  final List<Edition> editions;

  /// Groups the credit lines say the text was taken from.
  final List<String> sources;

  /// Distinct packaged illustrations referenced from the text, cover page
  /// excluded.
  final int images;

  /// Images left as remote links because their download failed (upstream
  /// skips them and keeps the site URL).
  final int missingImages;

  const VolumeQuality({
    required this.editions,
    required this.sources,
    required this.images,
    required this.missingImages,
  });

  /// Comma-separated [Edition.code]s, as stored in the database.
  String get editionCodes => editions.map((e) => e.code).join(',');

  Map<String, Object?> toJson() => {
    'editions': editionCodes,
    'sources': sources,
    'images': images,
    'missingImages': missingImages,
  };

  factory VolumeQuality.fromJson(Map<String, Object?> json) => VolumeQuality(
    editions: parseEditions(json['editions'] as String? ?? ''),
    sources: (json['sources'] as List? ?? const []).cast<String>(),
    images: json['images'] as int? ?? 0,
    missingImages: json['missingImages'] as int? ?? 0,
  );
}

/// Parses [VolumeQuality.editionCodes], skipping unknown codes.
List<Edition> parseEditions(String codes) => [
  for (final c in codes.split(','))
    for (final e in Edition.values)
      if (e.code == c) e,
];

final _illustrationChapter = RegExp(r'插[图圖画畫]|彩[页頁插图圖]');

/// Whether a catalog chapter is the site's illustration chapter.
bool isIllustrationChapter(String name) => _illustrationChapter.hasMatch(name);

final _credit = RegExp(
  r'(臺版|台版|網譯web版|网译web版|網譯版|网译版)\s*(?:轉自|转自)\s*([^\n]{1,40})',
  caseSensitive: false,
);
final _trailingPunctuation = RegExp(r'[\s」』）)\]】。，,.、:：]+$');
final _img = RegExp(r'''<img\b[^>]*?\bsrc\s*=\s*["']([^"']*)["']''');
final _tag = RegExp(r'<[^>]+>');
final _remote = RegExp(r'^(?:https?:)?//', caseSensitive: false);

/// Credit lines found in [text]: the editions they name and the groups the
/// text was taken from, each in order of first appearance.
({List<Edition> editions, List<String> groups}) parseCredits(String text) {
  final editions = <Edition>[];
  final groups = <String>[];
  for (final m in _credit.allMatches(text)) {
    final edition = _edition(m.group(1)!);
    if (!editions.contains(edition)) editions.add(edition);
    final group = m.group(2)!.replaceAll(_trailingPunctuation, '').trim();
    if (group.isNotEmpty && !groups.contains(group)) groups.add(group);
  }
  return (editions: editions, groups: groups);
}

/// Cover page added by the layout step; it repeats an existing image.
const _coverPage = 'bili-cover.xhtml';

/// Reads the quality signals from a finished or upstream EPUB.
VolumeQuality analyzeEpub(List<int> epubBytes) {
  final archive = ZipDecoder().decodeBytes(epubBytes);
  final editions = <Edition>[];
  final sources = <String>[];
  final local = <String>{};
  final remote = <String>{};
  for (final f in archive.files) {
    final lower = f.name.toLowerCase();
    if (!f.isFile || !(lower.endsWith('.xhtml') || lower.endsWith('.html'))) {
      continue;
    }
    final markup = utf8.decode(f.readBytes()!, allowMalformed: true);
    final credits = parseCredits(markup.replaceAll(_tag, '\n'));
    for (final e in credits.editions) {
      if (!editions.contains(e)) editions.add(e);
    }
    for (final s in credits.groups) {
      if (!sources.contains(s)) sources.add(s);
    }
    if (lower.endsWith(_coverPage)) continue;
    for (final m in _img.allMatches(markup)) {
      final src = m.group(1)!.trim();
      if (src.isEmpty) continue;
      if (_remote.hasMatch(src)) {
        remote.add(src);
      } else {
        local.add(src.split('/').last);
      }
    }
  }
  return VolumeQuality(
    editions: editions,
    sources: sources,
    images: local.length,
    missingImages: remote.length,
  );
}

Edition _edition(String label) {
  final l = label.toLowerCase();
  if (l.contains('web')) return Edition.web;
  if (l.contains('譯') || l.contains('译')) return Edition.fan;
  return Edition.taiwan;
}

/// Stores [sources] in one text column; group names never contain newlines.
String encodeSources(List<String> sources) => sources.join('\n');

List<String> decodeSources(String? stored) => [
  for (final s in (stored ?? '').split('\n'))
    if (s.isNotEmpty) s,
];
