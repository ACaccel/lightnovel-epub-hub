import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../text/script.dart';
import 'href.dart';
import 'layout.dart';
import 'script_detect.dart';

/// The input file is not a readable EPUB. The ZIP decoder reads bytes that
/// are not a ZIP as an empty archive, so this is checked explicitly instead of
/// writing an empty book.
class InvalidEpubException implements Exception {
  /// Name of the input file.
  final String file;
  final String reason;

  InvalidEpubException(this.file, this.reason);

  @override
  String toString() => '$file 不是有效的 EPUB：$reason';
}

class PostprocessResult {
  /// Value written to `dc:language`.
  final String language;

  /// Whether the text was converted into the target script.
  final bool converted;

  /// Traditional ratio measured on the input text.
  final double traditionalRatio;

  const PostprocessResult({
    required this.language,
    required this.converted,
    required this.traditionalRatio,
  });
}

/// Fixes known upstream EPUB defects and converts into the target script.
///
/// Corrects `dc:language` and xhtml language attributes, repairs image media
/// types by sniffing bytes (hrefs are kept), and converts all human-readable
/// text into [script] with OpenCC unless it is already in that script. Adds
/// `calibre:series` from [series] when upstream left it out. Then applies
/// the book layout ([applyLayout]). Entries that need no change are copied
/// unchanged.
Future<PostprocessResult> postprocessEpub(
  String inputPath,
  String outputPath, {
  required Script script,
  String? series,
}) => _process(inputPath, outputPath, script: script, series: series);

/// Converts a finished library EPUB into [script]: text, metadata and
/// language tags only, without the other post-processing steps.
Future<PostprocessResult> convertEpubScript(
  String inputPath,
  String outputPath, {
  required Script script,
}) => _process(inputPath, outputPath, script: script, layout: false);

Future<PostprocessResult> _process(
  String inputPath,
  String outputPath, {
  required Script script,
  String? series,
  bool layout = true,
}) async {
  final file = p.basename(inputPath);
  final Archive input;
  try {
    input = ZipDecoder().decodeBytes(await File(inputPath).readAsBytes());
  } on FormatException catch (e) {
    throw InvalidEpubException(file, '無法解壓縮（${e.message}）');
  }
  final entries = <String, ArchiveFile>{
    for (final f in input.files)
      if (f.isFile) f.name: f,
  };
  // mimetype may be missing (it is written below); these two may not.
  if (!entries.containsKey('META-INF/container.xml')) {
    throw InvalidEpubException(file, '缺少 META-INF/container.xml');
  }
  if (!entries.keys.any((n) => n.toLowerCase().endsWith('.opf'))) {
    throw InvalidEpubException(file, '缺少 OPF 檔');
  }

  final xhtmlDocs = <String, XmlDocument>{};
  final xmlDocs = <String, XmlDocument>{}; // opf and ncx
  for (final name in entries.keys) {
    final lower = name.toLowerCase();
    final isXhtml = lower.endsWith('.xhtml') || lower.endsWith('.html');
    final isOther = lower.endsWith('.opf') || lower.endsWith('.ncx');
    if (!isXhtml && !isOther) continue;
    try {
      final doc = XmlDocument.parse(_decode(entries[name]!));
      (isXhtml ? xhtmlDocs : xmlDocs)[name] = doc;
    } on XmlException {
      // Leave unparseable entries untouched rather than failing the book.
    } on FormatException {
      // Not UTF-8: converting would have to guess, so leave it as it is.
      stderr.writeln('postprocess: skipping $name (invalid UTF-8)');
    }
  }

  final sample = StringBuffer();
  for (final doc in xhtmlDocs.values) {
    if (doc.rootElement.name.local != 'html') continue;
    sample.write(doc.rootElement.innerText);
    if (sample.length > 200000) break;
  }
  final ratio = await traditionalRatio(sample.toString());
  final isTraditional = ratio >= traditionalThreshold;
  final converted = isTraditional != (script == Script.traditional);
  final language = script == Script.traditional ? 'zh-TW' : 'zh-CN';

  final changed = <String>{};

  // Before conversion, so a simplified series name is converted too.
  if (series != null && series.isNotEmpty) {
    for (final e in xmlDocs.entries) {
      if (!e.key.toLowerCase().endsWith('.opf')) continue;
      if (_addSeries(e.value, series)) changed.add(e.key);
    }
  }

  if (converted) {
    final targets = <_Target>[];
    for (final e in xhtmlDocs.entries) {
      _collectXhtml(e.key, e.value, targets);
    }
    for (final e in xmlDocs.entries) {
      final lower = e.key.toLowerCase();
      if (lower.endsWith('.opf')) {
        _collectOpf(e.key, e.value, targets);
      } else {
        _collectNcx(e.key, e.value, targets);
      }
    }
    final results = await script.convert([for (final t in targets) t.value]);
    for (var i = 0; i < targets.length; i++) {
      if (targets[i].apply(results[i])) changed.add(targets[i].entry);
    }
  }

  for (final e in xhtmlDocs.entries) {
    if (_setLang(e.value.rootElement, language)) changed.add(e.key);
    if (layout && _replaceCenter(e.value)) changed.add(e.key);
  }
  for (final e in xmlDocs.entries) {
    if (!e.key.toLowerCase().endsWith('.opf')) continue;
    if (_fixOpf(e.key, e.value, entries, language)) changed.add(e.key);
  }
  final added = layout
      ? applyLayout(
          xhtmlDocs: xhtmlDocs,
          xmlDocs: xmlDocs,
          changed: changed,
          language: language,
          readEntry: (path) => entries[path]?.readBytes(),
        )
      : const <String, List<int>>{};

  final output = Archive();
  final mimetype = entries['mimetype'];
  output.add(
    ArchiveFile.bytes(
      'mimetype',
      mimetype == null
          ? utf8.encode('application/epub+zip')
          : mimetype.readBytes()!,
    )..compression = CompressionType.none,
  );
  for (final e in entries.entries) {
    if (e.key == 'mimetype') continue;
    final List<int> bytes;
    if (changed.contains(e.key)) {
      final doc = xhtmlDocs[e.key] ?? xmlDocs[e.key]!;
      bytes = utf8.encode(doc.toXmlString());
    } else {
      bytes = e.value.readBytes()!;
    }
    output.add(
      ArchiveFile.bytes(e.key, bytes)..compression = CompressionType.deflate,
    );
  }
  for (final e in added.entries) {
    if (entries.containsKey(e.key)) continue;
    output.add(
      ArchiveFile.bytes(e.key, e.value)..compression = CompressionType.deflate,
    );
  }

  final encoded = ZipEncoder().encodeBytes(output);
  await File(outputPath).writeAsBytes(encoded, flush: true);

  return PostprocessResult(
    language: language,
    converted: converted,
    traditionalRatio: ratio,
  );
}

String _decode(ArchiveFile f) => utf8.decode(f.readBytes()!);

/// A convertible string inside an XML document plus how to write it back.
class _Target {
  final String entry;
  final String value;
  final void Function(String) _set;

  _Target(this.entry, this.value, this._set);

  /// Writes [converted]; returns whether it differs from the original.
  bool apply(String converted) {
    if (converted == value) return false;
    _set(converted);
    return true;
  }
}

bool _hasCjk(String s) => s.runes.any(
  (r) => (r >= 0x3400 && r <= 0x4DBF) || (r >= 0x4E00 && r <= 0x9FFF),
);

void _addText(String entry, XmlText node, List<_Target> out) {
  final v = node.value;
  if (v.trim().isEmpty || !_hasCjk(v)) return;
  out.add(_Target(entry, v, (s) => node.value = s));
}

void _collectTextUnder(String entry, XmlElement el, List<_Target> out) {
  for (final n in el.descendants) {
    if (n is XmlText && n is! XmlCDATA) _addText(entry, n, out);
  }
}

void _collectXhtml(String entry, XmlDocument doc, List<_Target> out) {
  for (final n in doc.rootElement.descendants) {
    if (n is XmlText && n is! XmlCDATA) {
      final parent = n.parentElement?.name.local;
      if (parent == 'style' || parent == 'script') continue;
      _addText(entry, n, out);
    } else if (n is XmlElement) {
      for (final attr in n.attributes) {
        final name = attr.name.qualified;
        if ((name == 'title' || name == 'alt') && _hasCjk(attr.value)) {
          out.add(_Target(entry, attr.value, (s) => attr.value = s));
        }
      }
    }
  }
}

const _opfTextElements = {
  'title',
  'creator',
  'description',
  'subject',
  'publisher',
};

void _collectOpf(String entry, XmlDocument doc, List<_Target> out) {
  for (final el in doc.rootElement.descendantElements) {
    final name = el.name.local;
    if (_opfTextElements.contains(name) && el.name.prefix == 'dc') {
      _collectTextUnder(entry, el, out);
    } else if (name == 'meta' && el.getAttribute('name') == 'calibre:series') {
      final attr = el.getAttributeNode('content');
      if (attr != null && _hasCjk(attr.value)) {
        out.add(_Target(entry, attr.value, (s) => attr.value = s));
      }
    } else if (name == 'meta' &&
        el.getAttribute('property') == 'belongs-to-collection') {
      // EPUB 3 series name, written by engines other than bili_novel_packer.
      _collectTextUnder(entry, el, out);
    }
  }
}

void _collectNcx(String entry, XmlDocument doc, List<_Target> out) {
  for (final el in doc.rootElement.descendantElements) {
    final name = el.name.local;
    if (name == 'docTitle' || name == 'navLabel') {
      _collectTextUnder(entry, el, out);
    }
  }
}

/// Replaces obsolete `<center>` (copied from site HTML by upstream, rejected
/// by EPUB 3 validators) with a centered `<div>`; returns whether it changed.
bool _replaceCenter(XmlDocument doc) {
  final centers = doc.descendantElements
      .where((e) => e.name.local.toLowerCase() == 'center')
      .toList();
  // Innermost first, so an outer copy picks up already-replaced children.
  for (final el in centers.reversed) {
    final style = el.getAttribute('style');
    final div = XmlElement(
      XmlName('div'),
      [
        for (final a in el.attributes)
          if (a.name.qualified != 'style') a.copy(),
        XmlAttribute(
          XmlName('style'),
          style == null || style.isEmpty
              ? 'text-align: center'
              : 'text-align: center; $style',
        ),
      ],
      [for (final c in el.children) c.copy()],
    );
    el.replace(div);
  }
  return centers.isNotEmpty;
}

/// Sets `xml:lang` and `lang` on an xhtml root; returns whether it changed.
bool _setLang(XmlElement root, String language) {
  var changed = false;
  for (final name in const ['xml:lang', 'lang']) {
    if (root.getAttribute(name) == language) continue;
    root.setAttribute(name, language);
    changed = true;
  }
  return changed;
}

/// Upstream sets `calibre:series` only for volume names ending in a number
/// or 第N卷, so 上冊, 短篇集 and the like fall out of the series. The index is
/// left out because no reliable position can be derived for them.
bool _addSeries(XmlDocument opf, String series) {
  final metadata = opf.rootElement.childElements
      .where((e) => e.name.local == 'metadata')
      .firstOrNull;
  if (metadata == null) return false;
  final exists = metadata.childElements.any(
    (e) => e.name.local == 'meta' && e.getAttribute('name') == 'calibre:series',
  );
  if (exists) return false;
  metadata.children.add(
    XmlElement(XmlName('meta'), [
      XmlAttribute(XmlName('name'), 'calibre:series'),
      XmlAttribute(XmlName('content'), series),
    ]),
  );
  return true;
}

bool _fixOpf(
  String opfPath,
  XmlDocument doc,
  Map<String, ArchiveFile> entries,
  String language,
) {
  var changed = false;
  final opfDir = p.posix.dirname(opfPath);
  for (final el in doc.rootElement.descendantElements) {
    final name = el.name.local;
    if (name == 'language' && el.name.prefix == 'dc') {
      if (el.innerText != language) {
        el.children
          ..clear()
          ..add(XmlText(language));
        changed = true;
      }
    } else if (name == 'item') {
      final type = el.getAttribute('media-type');
      final href = el.getAttribute('href');
      if (type == null || href == null || !type.startsWith('image/')) continue;
      final entry =
          entries[p.posix.normalize(
            p.posix.join(opfDir, decodeHref(href.split('#').first)),
          )];
      if (entry == null) continue;
      final sniffed = _sniffImage(entry.readBytes()!);
      if (sniffed != null && sniffed != type) {
        el.setAttribute('media-type', sniffed);
        changed = true;
      }
    }
  }
  return changed;
}

String? _sniffImage(List<int> b) {
  bool at(int i, List<int> sig) {
    if (b.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (b[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) {
    return 'image/webp';
  }
  return null;
}
