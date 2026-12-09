import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/epub/file_name.dart';
import 'package:lightnovel_epub_hub/epub/postprocess.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:lightnovel_epub_hub/epub/script_detect.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3];
const _jpg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];

const _simplified = '这是一个关于龙与勇者的故事。他们在开发时间里学习了很多东西，发现了门后面的世界。';
const _traditional = '這是一個關於龍與勇者的故事。他們在開發時間裡學習了很多東西，發現了門後面的世界。';

List<int> _buildEpub(
  String body,
  String title, {
  String lang = 'zh-CN',
  bool series = true,
}) {
  String xhtml(String inner) =>
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="$lang">'
      '<head><title>$title</title><style>.a{color:red}</style></head>'
      '<body>$inner</body></html>';
  final seriesMeta = series
      ? '<meta name="calibre:series" content="$title"/>'
            '<meta name="calibre:series_index" content="1"/>'
            '<meta property="belongs-to-collection" id="s1">$title</meta>'
      : '';
  final files = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode(
      '<?xml version="1.0"?><container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
      '<rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>',
    ),
    'OEBPS/content.opf': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'unique-identifier="bookId" version="3.0"><metadata>'
      '<dc:identifier id="bookId">uuid-1</dc:identifier>'
      '<dc:language>zh-CN</dc:language>'
      '<dc:title>$title</dc:title><dc:creator>$title</dc:creator>'
      '<dc:description>$body</dc:description>'
      '<dc:subject>$title</dc:subject><dc:publisher>$title</dc:publisher>'
      '$seriesMeta'
      '</metadata><manifest>'
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
      '<item id="nav" href="toc.xhtml" media-type="application/xhtml+xml" '
      'properties="nav"/>'
      '<item id="chapter000001.xhtml" href="chapter000001.xhtml" '
      'media-type="application/xhtml+xml"/>'
      '<item id="images_000001_jpg" href="images/000001.jpg" '
      'media-type="image/jpeg"/>'
      '<item id="images_000002_jpg" href="images/000002.jpg" '
      'media-type="image/jpeg"/>'
      '</manifest><spine toc="ncx"><itemref idref="chapter000001.xhtml"/>'
      '</spine></package>',
    ),
    'OEBPS/toc.ncx': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8" standalone="no"?>'
      '<ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">'
      '<docTitle><text>$title</text></docTitle><navMap><navPoint id="n1">'
      '<navLabel><text>$title</text></navLabel>'
      '<content src="chapter000001.xhtml"/></navPoint></navMap></ncx>',
    ),
    'OEBPS/toc.xhtml': utf8.encode(
      xhtml(
        '<nav><ol><li><a href="chapter000001.xhtml">$title</a></li></ol>'
        '</nav>',
      ),
    ),
    'OEBPS/chapter000001.xhtml': utf8.encode(
      xhtml(
        '<h1 title="$title">$title</h1><p>$body</p>'
        '<img src="images/000001.jpg" alt="$title"/>',
      ),
    ),
    'OEBPS/images/000001.jpg': _png,
    'OEBPS/images/000002.jpg': _jpg,
  };
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.add(
      ArchiveFile.bytes(name, bytes)
        ..compression = name == 'mimetype'
            ? CompressionType.none
            : CompressionType.deflate,
    );
  });
  return ZipEncoder().encodeBytes(archive);
}

String _text(Archive a, String name) =>
    utf8.decode(a.findFile(name)!.readBytes()!);

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('epub_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(PostprocessResult, Archive, List<int>)> run(
    List<int> epub, {
    required Script script,
    String? series,
  }) async {
    final input = File('${tmp.path}/in.epub')..writeAsBytesSync(epub);
    final out = '${tmp.path}/out.epub';
    final r = await postprocessEpub(
      input.path,
      out,
      script: script,
      series: series,
    );
    final bytes = File(out).readAsBytesSync();
    return (r, ZipDecoder().decodeBytes(bytes), bytes);
  }

  group('traditionalRatio', () {
    test('simplified text is low', () async {
      expect(await traditionalRatio(_simplified), lessThan(0.2));
    });
    test('traditional text is high', () async {
      expect(await traditionalRatio(_traditional), greaterThan(0.8));
    });
    test('neutral text is 0.5', () async {
      expect(await traditionalRatio('人 一 二 abc'), 0.5);
      expect(await traditionalRatio(''), 0.5);
    });
  });

  group('postprocessEpub', () {
    test('converts simplified book to traditional', () async {
      final (r, a, bytes) = await run(
        _buildEpub(_simplified, '龙与勇者'),
        script: Script.traditional,
      );
      expect(r.converted, isTrue);
      expect(r.language, 'zh-TW');
      expect(r.traditionalRatio, lessThan(0.6));

      // mimetype is the first local entry and stored uncompressed.
      expect(String.fromCharCodes(bytes.sublist(30, 38)), 'mimetype');
      expect(bytes[8] | (bytes[9] << 8), 0);
      expect(a.files.first.name, 'mimetype');

      final opf = _text(a, 'OEBPS/content.opf');
      final opfDoc = XmlDocument.parse(opf);
      expect(opf, contains('<dc:title>龍與勇者</dc:title>'));
      expect(opf, contains('<dc:language>zh-TW</dc:language>'));
      expect(opf, contains('name="calibre:series" content="龍與勇者"'));
      expect(
        opf,
        contains('<meta property="belongs-to-collection" id="s1">龍與勇者</meta>'),
      );
      expect(opf, contains('<dc:identifier id="bookId">uuid-1'));
      expect(opf, contains('id="chapter000001.xhtml" href="chapter000001'));
      expect(opf, contains('<dc:publisher>龍與勇者</dc:publisher>'));
      expect(opfDoc.rootElement.name.local, 'package');

      final ch = _text(a, 'OEBPS/chapter000001.xhtml');
      XmlDocument.parse(ch);
      expect(ch, contains('龍'));
      expect(ch, contains('title="龍與勇者"'));
      expect(ch, contains('alt="龍與勇者"'));
      expect(ch, contains('src="images/000001.jpg"'));
      expect(ch, contains('xml:lang="zh-TW"'));
      expect(ch, contains('.a{color:red}'));

      final ncx = _text(a, 'OEBPS/toc.ncx');
      expect(ncx, contains('<text>龍與勇者</text>'));
      expect(ncx, contains('src="chapter000001.xhtml"'));
      expect(_text(a, 'OEBPS/toc.xhtml'), contains('龍與勇者'));
      expect(_text(a, 'META-INF/container.xml'), contains('OEBPS/content.opf'));
    });

    test('adds a converted series name when upstream left it out', () async {
      final (_, a, _) = await run(
        _buildEpub(_simplified, '龙与勇者 上册', series: false),
        script: Script.traditional,
        series: '龙与勇者',
      );
      final opf = _text(a, 'OEBPS/content.opf');
      expect(opf, contains('<meta name="calibre:series" content="龍與勇者"/>'));
      expect(opf, isNot(contains('calibre:series_index')));
    });

    test('keeps the series upstream set', () async {
      final (_, a, _) = await run(
        _buildEpub(_simplified, '龙与勇者'),
        script: Script.traditional,
        series: '别的名字',
      );
      final opf = _text(a, 'OEBPS/content.opf');
      expect('calibre:series"'.allMatches(opf), hasLength(1));
      expect(opf, contains('name="calibre:series" content="龍與勇者"'));
    });

    test('fixes image media types without renaming', () async {
      final (_, a, _) = await run(
        _buildEpub(_simplified, '龙与勇者'),
        script: Script.traditional,
      );
      final opf = _text(a, 'OEBPS/content.opf');
      expect(opf, contains('href="images/000001.jpg" media-type="image/png"'));
      expect(opf, contains('href="images/000002.jpg" media-type="image/jpeg"'));
      expect(a.findFile('OEBPS/images/000001.jpg')!.readBytes(), _png);
    });

    test('keeps simplified text for a simplified target', () async {
      final (r, a, _) = await run(
        _buildEpub(_simplified, '龙与勇者'),
        script: Script.simplified,
      );
      expect(r.converted, isFalse);
      expect(r.language, 'zh-CN');
      expect(_text(a, 'OEBPS/content.opf'), contains('<dc:title>龙与勇者<'));
      expect(_text(a, 'OEBPS/chapter000001.xhtml'), contains('龙'));
    });

    test('replaces obsolete center elements, including nested ones', () async {
      final (_, a, _) = await run(
        _buildEpub(
          '<p>开头</p><center class="c"><center>龙</center>与勇者</center>',
          '龙与勇者',
        ),
        script: Script.simplified,
      );
      final ch = _text(a, 'OEBPS/chapter000001.xhtml');
      expect(ch, isNot(contains('<center')));
      expect(
        ch,
        contains(
          '<div class="c" style="text-align: center">'
          '<div style="text-align: center">龙</div>与勇者</div>',
        ),
      );
    });

    test('converts traditional input for a simplified target', () async {
      final (r, a, _) = await run(
        _buildEpub(_traditional, '龍與勇者'),
        script: Script.simplified,
      );
      expect(r.converted, isTrue);
      expect(r.language, 'zh-CN');
      expect(_text(a, 'OEBPS/content.opf'), contains('<dc:title>龙与勇者<'));
    });

    test('convertEpubScript converts a finished book only', () async {
      final input = File('${tmp.path}/in.epub')
        ..writeAsBytesSync(_buildEpub('<p>开头</p><center>龙</center>', '龙与勇者'));
      final out = '${tmp.path}/out.epub';
      final r = await convertEpubScript(
        input.path,
        out,
        script: Script.traditional,
      );
      final a = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
      expect(r.language, 'zh-TW');
      expect(_text(a, 'OEBPS/content.opf'), contains('<dc:title>龍與勇者<'));
      // Layout steps such as replacing <center> are left out.
      expect(_text(a, 'OEBPS/chapter000001.xhtml'), contains('<center>'));
    });

    test('refuses input that is not an EPUB', () async {
      final notZip = File('${tmp.path}/broken.epub')..writeAsStringSync('x');
      final noContainer = File('${tmp.path}/bare.epub')
        ..writeAsBytesSync(
          ZipEncoder().encodeBytes(
            Archive()..add(ArchiveFile.bytes('OEBPS/a.xhtml', [1, 2, 3])),
          ),
        );
      for (final input in [notZip, noContainer]) {
        final out = '${tmp.path}/out.epub';
        await expectLater(
          postprocessEpub(input.path, out, script: Script.traditional),
          throwsA(isA<InvalidEpubException>()),
        );
        expect(File(out).existsSync(), isFalse);
      }
    });

    test('traditional input is not converted but tagged zh-TW', () async {
      final epub = _buildEpub(_traditional, '龍與勇者');
      final (r, a, _) = await run(epub, script: Script.traditional);
      expect(r.converted, isFalse);
      expect(r.language, 'zh-TW');
      expect(r.traditionalRatio, greaterThanOrEqualTo(0.6));
      expect(_text(a, 'OEBPS/content.opf'), contains('zh-TW'));
      expect(_text(a, 'OEBPS/chapter000001.xhtml'), contains(_traditional));
      // Untouched entries stay byte-identical.
      expect(
        a.findFile('OEBPS/toc.ncx')!.readBytes(),
        ZipDecoder().decodeBytes(epub).findFile('OEBPS/toc.ncx')!.readBytes(),
      );
    });
  });

  group('malformed input', () {
    List<int> edited(
      List<int> epub,
      String name,
      List<int> Function(List<int> old) change,
    ) {
      final archive = Archive();
      for (final f in ZipDecoder().decodeBytes(epub)) {
        final bytes = f.readBytes()!;
        archive.add(
          ArchiveFile.bytes(f.name, f.name == name ? change(bytes) : bytes)
            ..compression = f.name == 'mimetype'
                ? CompressionType.none
                : CompressionType.deflate,
        );
      }
      return ZipEncoder().encodeBytes(archive);
    }

    test('a chapter that is not UTF-8 is left untouched', () async {
      final bad = [...utf8.encode('<html><body>'), 0xFF, 0xFE, 0x80];
      final (r, a, _) = await run(
        edited(
          _buildEpub(_simplified, '龙与勇者'),
          'OEBPS/chapter000001.xhtml',
          (_) => bad,
        ),
        script: Script.traditional,
      );
      expect(a.findFile('OEBPS/chapter000001.xhtml')!.readBytes(), bad);
      expect(r.language, 'zh-TW');
    });

    test('a malformed percent escape in an href does not fail', () async {
      String swap(String s) =>
          s.replaceAll('images/000001.jpg', 'images/1%.jpg');
      final epub = _buildEpub(_simplified, '龙与勇者');
      final withOpf = edited(
        epub,
        'OEBPS/content.opf',
        (old) => utf8.encode(swap(utf8.decode(old))),
      );
      final both = edited(
        withOpf,
        'OEBPS/chapter000001.xhtml',
        (old) => utf8.encode(swap(utf8.decode(old))),
      );
      final (_, a, _) = await run(both, script: Script.traditional);
      expect(_text(a, 'OEBPS/content.opf'), contains('images/1%.jpg'));
    });
  });

  group('file names', () {
    test('safeFileName replaces reserved characters and trims', () {
      expect(
        safeFileName(' a/b\\c:d*e?f"g<h>i|j\u0001k. '),
        'a_b_c_d_e_f_g_h_i_j_k',
      );
      expect(safeFileName('..hidden..'), 'hidden');
    });

    test('safeFileName limits length by bytes on code point boundaries', () {
      for (final unit in ['龍', '😀', 'a']) {
        final name = safeFileName(unit * 200);
        expect(utf8.encode(name).length, lessThanOrEqualTo(maxSafeNameBytes));
        expect(name.runes.every((r) => String.fromCharCode(r) == unit), isTrue);
      }
    });

    test('safeFileName keeps the extension of a long name', () {
      final name = safeFileName('${'龍' * 200}.epub');
      expect(name, endsWith('.epub'));
      expect(utf8.encode(name).length, lessThanOrEqualTo(maxSafeNameBytes));
    });

    test('safeFileName prefixes Windows device names', () {
      expect(safeFileName('CON'), '_CON');
      expect(safeFileName('nul.epub'), '_nul.epub');
      expect(safeFileName('Com1.tar.gz'), '_Com1.tar.gz');
      expect(safeFileName('console'), 'console');
      expect(safeFileName('COM0'), 'COM0');
    });

    test('safeFileName never returns an empty name', () {
      expect(safeFileName(''), 'untitled');
      expect(safeFileName(' . .. '), 'untitled');
    });
  });
}
