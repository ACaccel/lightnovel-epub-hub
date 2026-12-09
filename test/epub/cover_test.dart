import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/epub/cover.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _container =
    '<?xml version="1.0"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

String _opf({String metadata = '', required String manifest}) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:title>書</dc:title>$metadata</metadata>'
    '<manifest>$manifest</manifest><spine/></package>';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('cover_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String write(Map<String, Object> files) {
    final archive = Archive();
    for (final e in files.entries) {
      final value = e.value;
      archive.addFile(
        ArchiveFile.bytes(
          e.key,
          value is String ? utf8.encode(value) : value as List<int>,
        ),
      );
    }
    final path = p.join(tmp.path, 'book.epub');
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    return path;
  }

  test('reads the item marked cover-image relative to the package', () {
    final path = write({
      'META-INF/container.xml': _container,
      'OEBPS/content.opf': _opf(
        manifest:
            '<item id="a" href="images/000000.jpg" media-type="image/jpeg"/>'
            '<item id="b" href="images/%E5%B0%81.jpg" media-type="image/jpeg" '
            'properties="cover-image"/>',
      ),
      'OEBPS/images/000000.jpg': [1],
      'OEBPS/images/封.jpg': [2, 3],
    });
    expect(epubCover(path), [2, 3]);
  });

  test('falls back to the item the EPUB 2 cover meta names', () {
    final path = write({
      'META-INF/container.xml': _container,
      'OEBPS/content.opf': _opf(
        metadata: '<meta name="cover" content="c"/>',
        manifest:
            '<item id="x" href="images/1.jpg" media-type="image/jpeg"/>'
            '<item id="c" href="../cover.png" media-type="image/png"/>',
      ),
      'OEBPS/images/1.jpg': [1],
      'cover.png': [9],
    });
    expect(epubCover(path), [9]);
  });

  test('is null without a cover or for a file that is not an EPUB', () {
    final none = write({
      'META-INF/container.xml': _container,
      'OEBPS/content.opf': _opf(
        manifest: '<item id="x" href="c1.xhtml" media-type="text/html"/>',
      ),
    });
    expect(epubCover(none), isNull);

    final junk = p.join(tmp.path, 'junk.epub');
    File(junk).writeAsStringSync('not a zip');
    expect(epubCover(junk), isNull);
  });
}
