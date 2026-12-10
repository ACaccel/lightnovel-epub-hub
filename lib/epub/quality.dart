import 'dart:convert';

import 'package:archive/archive.dart';

/// Which translation a volume's repost credit names.
///
/// The site reposts community uploads and keeps their credit line, e.g.
/// "臺版 轉自 輕之國度" or "網譯web版 轉自 百度貼吧"; that line is the only
/// reliable signal of the edition. A file without one but with a fan
/// translator's credit gets an inferred edition ([inferEdition]).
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

  /// The text credits a fan translator ("翻譯：…", "翻譯by …") or names a
  /// repost group without an edition ("轉自 百度貼吧").
  final bool fanCredit;

  const VolumeQuality({
    required this.editions,
    required this.sources,
    required this.images,
    required this.missingImages,
    this.fanCredit = false,
  });

  /// Comma-separated [Edition.code]s, as stored in the database.
  String get editionCodes => editions.map((e) => e.code).join(',');

  Map<String, Object?> toJson() => {
    'editions': editionCodes,
    'sources': sources,
    'images': images,
    'missingImages': missingImages,
    'fanCredit': fanCredit,
  };

  factory VolumeQuality.fromJson(Map<String, Object?> json) => VolumeQuality(
    editions: parseEditions(json['editions'] as String? ?? ''),
    sources: (json['sources'] as List? ?? const []).cast<String>(),
    images: json['images'] as int? ?? 0,
    missingImages: json['missingImages'] as int? ?? 0,
    fanCredit: json['fanCredit'] == true,
  );
}

/// The edition of a file whose credits name none: a fan translation of the
/// web serial when the source files the book as a web novel, otherwise of
/// the published edition. Null when the credits name an edition or nothing
/// points to a fan translation.
Edition? inferEdition(VolumeQuality quality, {required bool webNovel}) =>
    _infer(quality.editions, quality.fanCredit, webNovel);

Edition? _infer(List<Edition> named, bool fanCredit, bool webNovel) =>
    named.isEmpty && fanCredit ? (webNovel ? Edition.web : Edition.fan) : null;

/// Editions to store for a file, as [VolumeQuality.editionCodes], and
/// whether they were inferred.
({List<Edition> editions, bool inferred}) storedEditions(
  VolumeQuality quality, {
  required bool webNovel,
}) => resolveEditions(
  quality.editions,
  fanCredit: quality.fanCredit,
  webNovel: webNovel,
);

/// [named] editions, or the inferred one ([inferEdition]) when there are none;
/// shared by downloaded files and pre-download probes so both read credits
/// the same way.
({List<Edition> editions, bool inferred}) resolveEditions(
  List<Edition> named, {
  required bool fanCredit,
  required bool webNovel,
}) {
  final inferred = _infer(named, fanCredit, webNovel);
  return inferred == null
      ? (editions: named, inferred: false)
      : (editions: [inferred], inferred: true);
}

/// The editions [parseCredits] found, those named with 轉自 or 轉載 first.
List<Edition> namedEditions(List<Edition> editions, List<Edition> bare) => [
  ...editions,
  for (final e in bare)
    if (!editions.contains(e)) e,
];

/// Parses [VolumeQuality.editionCodes], skipping unknown codes.
List<Edition> parseEditions(String codes) => [
  for (final c in codes.split(','))
    for (final e in Edition.values)
      if (e.code == c) e,
];

final _illustrationChapter = RegExp(r'插[图圖画畫]|彩[页頁插图圖]');

/// Whether a catalog chapter is the site's illustration chapter.
bool isIllustrationChapter(String name) => _illustrationChapter.hasMatch(name);

const _editionWord = '臺版|台版|網譯web版|网译web版|網譯版|网译版';
const _space = r'[ \t\u3000]';

/// "臺版 轉自 輕之國度", also with 轉載 ("臺版 轉載 深夜讀書會").
final _credit = RegExp(
  '($_editionWord)\\s*(?:轉自|转自|轉載|转载)\\s*([^\\n]{1,40})',
  caseSensitive: false,
);

/// A line holding only the edition ("網譯版" under 轉載資訊) or the edition
/// and the group ("臺版 輕之國度×天使動漫錄入組"). Sentence punctuation
/// or no space after the edition word means story text.
final _bareCredit = RegExp(
  '^$_space*($_editionWord)'
  '(?:$_space+(?!$_space|[轉转][自載载])([^\\n。，！？]{1,40}?))?$_space*\$',
  multiLine: true,
  caseSensitive: false,
);

/// A line naming a repost group without an edition ("轉自 百度貼吧").
final _bareRepost = RegExp(
  '^$_space*(?:轉自|转自)$_space*([^\\n]{1,40})\$',
  multiLine: true,
);

/// A fan translator's credit line: "翻譯：…", "翻譯by …", or a short line
/// ending in the word ("惹事人茜卓(蘇茜)翻譯"). Story text mentioning a
/// translation has sentence punctuation or runs longer.
final _translatorCredit = RegExp(
  '^$_space*(?:翻[譯译]$_space*(?:by|[:：])'
  '|[^\\n。，、！？「」『』…]{1,30}翻[譯译]$_space*\$)',
  multiLine: true,
  caseSensitive: false,
);
final _trailingPunctuation = RegExp(r'[\s」』）)\]】。，,.、:：]+$');
final _img = RegExp(r'''<img\b[^>]*?\bsrc\s*=\s*["']([^"']*)["']''');
final _tag = RegExp(r'<[^>]+>');
final _remote = RegExp(r'^(?:https?:)?//', caseSensitive: false);

/// Credit lines found in [text], each list in order of first appearance:
/// the editions named with 轉自 or 轉載, the editions named by lines without
/// it ([_bareCredit]), the groups the text was taken from, and whether it
/// credits a fan translation without naming an edition.
///
/// Callers list [editions] before [bareEditions]: files read before the
/// bare form was known keep their stored edition order, which is part of a
/// file's identity (see placement).
({
  List<Edition> editions,
  List<Edition> bareEditions,
  List<String> groups,
  bool fanCredit,
})
parseCredits(String text) {
  final editions = <Edition>[];
  final bareEditions = <Edition>[];
  final groups = <String>[];
  void add(List<Edition> to, RegExpMatch m, int group) {
    final edition = _edition(m.group(1)!);
    if (!to.contains(edition)) to.add(edition);
    final g = (m.group(group) ?? '')
        .replaceAll(_trailingPunctuation, '')
        .trim();
    if (g.isNotEmpty && !groups.contains(g)) groups.add(g);
  }

  for (final m in _credit.allMatches(text)) {
    add(editions, m, 2);
  }
  for (final m in _bareCredit.allMatches(text)) {
    add(bareEditions, m, 2);
  }
  var fanCredit = _translatorCredit.hasMatch(text);
  for (final m in _bareRepost.allMatches(text)) {
    fanCredit = true;
    final g = m.group(1)!.replaceAll(_trailingPunctuation, '').trim();
    if (g.isNotEmpty && !groups.contains(g)) groups.add(g);
  }
  return (
    editions: editions,
    bareEditions: bareEditions,
    groups: groups,
    fanCredit: fanCredit,
  );
}

/// Cover page added by the layout step; it repeats an existing image.
const _coverPage = 'bili-cover.xhtml';

/// Reads the quality signals from a finished or upstream EPUB.
VolumeQuality analyzeEpub(List<int> epubBytes) {
  final archive = ZipDecoder().decodeBytes(epubBytes);
  final editions = <Edition>[];
  final bareEditions = <Edition>[];
  final sources = <String>[];
  var fanCredit = false;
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
    for (final e in credits.bareEditions) {
      if (!bareEditions.contains(e)) bareEditions.add(e);
    }
    for (final s in credits.groups) {
      if (!sources.contains(s)) sources.add(s);
    }
    fanCredit = fanCredit || credits.fanCredit;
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
    editions: namedEditions(editions, bareEditions),
    sources: sources,
    images: local.length,
    missingImages: remote.length,
    fanCredit: fanCredit,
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
