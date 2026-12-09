import 'dart:convert';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'href.dart';

/// The cover image of the EPUB at [path]: the manifest item marked
/// `cover-image` (EPUB 3), else the item the `cover` meta names (EPUB 2).
/// Null when the file has none or cannot be read as an EPUB.
List<int>? epubCover(String path) {
  final input = InputFileStream(path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final container = archive.findFile('META-INF/container.xml')?.readBytes();
    if (container == null) return null;
    final opfPath = XmlDocument.parse(
      _utf8(container),
    ).findAllElements('rootfile').firstOrNull?.getAttribute('full-path');
    if (opfPath == null) return null;
    final opfBytes = archive.findFile(opfPath)?.readBytes();
    if (opfBytes == null) return null;
    final opf = XmlDocument.parse(_utf8(opfBytes));
    final items = opf.findAllElements('item', namespaceUri: '*').toList();
    var cover = items
        .where(
          (i) => (i.getAttribute('properties') ?? '')
              .split(' ')
              .contains('cover-image'),
        )
        .firstOrNull;
    if (cover == null) {
      final id = opf
          .findAllElements('meta', namespaceUri: '*')
          .where((m) => m.getAttribute('name') == 'cover')
          .firstOrNull
          ?.getAttribute('content');
      cover = items.where((i) => i.getAttribute('id') == id).firstOrNull;
    }
    final href = cover?.getAttribute('href');
    if (href == null) return null;
    final entry = p.posix.normalize(
      p.posix.join(p.posix.dirname(opfPath), decodeHref(href)),
    );
    return archive.findFile(entry)?.readBytes();
  } catch (_) {
    return null;
  } finally {
    input.closeSync();
  }
}

String _utf8(List<int> bytes) =>
    const Utf8Decoder(allowMalformed: true).convert(bytes);
