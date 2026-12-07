import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/epub/layout.dart';
import 'package:lightnovel_epub_hub/epub/postprocess.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:test/test.dart';

import 'pictures.dart';

const _jpg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];

String _xhtml(String title, String body) =>
    '<?xml version="1.0" encoding="utf-8"?>\n<!DOCTYPE html>\n'
    '<html xmlns="http://www.w3.org/1999/xhtml" lang="zh-TW" xml:lang="zh-TW">'
    '<head><link rel="stylesheet" type="text/css" href="styles/style.css"/>'
    '<title>$title</title></head><body>'
    '<div class="chapter-title">$title</div>$body</body></html>';

/// Mirrors upstream's output: a front-matter chapter with credits, intro
/// and colour pages, then a story chapter. [colourPage] is the first colour
/// page and [cover] the cover thumbnail.
List<int> _upstreamEpub({
  List<int> colourPage = _jpg,
  List<int> cover = _jpg,
  bool coverPage = false,
}) {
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
      '<dc:language>zh-TW</dc:language><dc:title>書</dc:title>'
      '</metadata><manifest>'
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
      '<item id="nav" href="toc.xhtml" media-type="application/xhtml+xml" '
      'properties="nav"/>'
      '<item id="style_css" href="styles/style.css" media-type="text/css"/>'
      '${coverPage ? '<item id="c0" href="cover.xhtml" media-type="application/xhtml+xml"/>' : ''}'
      '<item id="c1" href="chapter000001.xhtml" '
      'media-type="application/xhtml+xml"/>'
      '<item id="c2" href="chapter000002.xhtml" '
      'media-type="application/xhtml+xml"/>'
      '<item id="img1" href="images/000001.jpg" media-type="image/jpeg"/>'
      '<item id="img2" href="images/000002.jpg" media-type="image/jpeg" '
      'properties="cover-image"/>'
      '</manifest><spine toc="ncx">${coverPage ? '<itemref idref="c0"/>' : ''}'
      '<itemref idref="c1"/><itemref idref="c2"/>'
      '</spine></package>',
    ),
    'OEBPS/toc.ncx': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">'
      '<docTitle><text>書</text></docTitle><navMap>'
      '<navPoint id="n1" playOrder="1"><navLabel><text>插圖</text></navLabel>'
      '<content src="chapter000001.xhtml"/></navPoint>'
      '<navPoint id="n2" playOrder="2"><navLabel><text>第一章</text></navLabel>'
      '<content src="chapter000002.xhtml"/></navPoint></navMap></ncx>',
    ),
    'OEBPS/toc.xhtml': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目錄</title>'
      '</head><body><nav epub:type="toc"><ol>'
      '<li><a href="chapter000001.xhtml">插圖</a></li>'
      '<li><a href="chapter000002.xhtml">第一章</a></li>'
      '</ol></nav></body></html>',
    ),
    'OEBPS/styles/style.css': utf8.encode('.chapter-title{text-align:center}'),
    'OEBPS/chapter000001.xhtml': utf8.encode(
      _xhtml(
        '插圖',
        '<p>臺版 轉自 輕之國度</p><p>錄入：某人</p><p>掃圖：某人</p>'
            '<p>————————————</p><p>內容簡介</p>'
            '<div class="duokan-image-single">'
            '<img src="images/000001.jpg" alt=""/></div>',
      ),
    ),
    'OEBPS/chapter000002.xhtml': utf8.encode(
      _xhtml(
        '第一章',
        '<p>「嗶～!? 」</p><p>＊＊＊</p><p>他說:好</p>'
            '<img src="images/000001.jpg" alt=""/>',
      ),
    ),
    if (coverPage)
      'OEBPS/cover.xhtml': utf8.encode(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>封面</title>'
        '</head><body><div><img src="images/000002.jpg" alt=""/></div>'
        '</body></html>',
      ),
    'OEBPS/images/000001.jpg': colourPage,
    'OEBPS/images/000002.jpg': cover,
  };
  final archive = Archive();
  files.forEach((name, bytes) => archive.add(ArchiveFile.bytes(name, bytes)));
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late Directory dir;
  late Map<String, String> out;

  Future<void> run({
    List<int>? colourPage,
    List<int>? cover,
    bool coverPage = false,
  }) async {
    final input = File('${dir.path}/in.epub')
      ..writeAsBytesSync(
        _upstreamEpub(
          colourPage: colourPage ?? _jpg,
          cover: cover ?? _jpg,
          coverPage: coverPage,
        ),
      );
    final output = '${dir.path}/out.epub';
    await postprocessEpub(input.path, output, script: Script.traditional);
    final archive = ZipDecoder().decodeBytes(File(output).readAsBytesSync());
    out = {
      for (final f in archive.files)
        if (!f.name.endsWith('.jpg')) f.name: utf8.decode(f.readBytes()!),
    };
  }

  setUp(() => dir = Directory.systemTemp.createTempSync('layout_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('adds a linked stylesheet and real chapter headings', () async {
    await run();
    expect(out['OEBPS/bili-layout.css'], contains('text-indent: 2em'));
    // Pages added here link only bili-layout.css, so it must style headings.
    expect(
      out['OEBPS/bili-layout.css'],
      matches(RegExp(r'h2\.chapter-title \{[^}]*text-align: center')),
    );
    final c2 = out['OEBPS/chapter000002.xhtml']!;
    expect(c2, contains('<h2 class="chapter-title">第一章</h2>'));
    expect(c2, contains('href="bili-layout.css"'));
    expect(out['OEBPS/toc.xhtml'], contains('href="bili-layout.css"'));
  });

  test('moves credits to an end page and colour pages first', () async {
    await run();
    final c1 = out['OEBPS/chapter000001.xhtml']!;
    expect(c1, isNot(contains('轉自')));
    expect(c1, isNot(contains('————')));
    expect(
      c1.indexOf('bili-illus'),
      lessThan(c1.indexOf('內容簡介')),
      reason: 'colour pages come before the intro',
    );
    final credits = out['OEBPS/bili-credits.xhtml']!;
    expect(credits, contains('<p>錄入：某人</p>'));
    final opf = out['OEBPS/content.opf']!;
    expect(RegExp(r'idref="([^"]+)"').allMatches(opf).map((m) => m[1]), [
      'bili-cover',
      'c1',
      'c2',
      'bili-credits',
    ]);
    expect(out['OEBPS/toc.xhtml'], contains('<a href="bili-credits.xhtml">'));
    expect(out['OEBPS/toc.ncx'], contains('playOrder="3"'));
  });

  test('adds a cover page and the cover meta', () async {
    await run();
    expect(
      out['OEBPS/bili-cover.xhtml'],
      contains('<img src="images/000002.jpg"'),
    );
    expect(
      out['OEBPS/content.opf'],
      contains('<meta name="cover" content="img2"/>'),
    );
  });

  test('keeps an engine cover page instead of adding another', () async {
    await run(coverPage: true);
    expect(out.containsKey('OEBPS/bili-cover.xhtml'), isFalse);
    expect(out['OEBPS/content.opf'], isNot(contains('bili-cover')));
  });

  test('uses the full-size scan of the cover from the front matter', () async {
    await run(colourPage: picture(600, 900), cover: picture(200, 300));
    final opf = out['OEBPS/content.opf']!;
    expect(
      opf,
      contains(
        'id="img1" href="images/000001.jpg" '
        'media-type="image/jpeg" properties="cover-image"',
      ),
    );
    expect(
      opf,
      contains(
        'id="img2" href="images/000002.jpg" '
        'media-type="image/jpeg"/>',
      ),
    );
    expect(opf, contains('<meta name="cover" content="img1"/>'));
    expect(
      out['OEBPS/bili-cover.xhtml'],
      contains('<img src="images/000001.jpg"'),
    );
  });

  test('keeps the cover when no front-matter picture matches', () async {
    await run(
      colourPage: picture(600, 900, scene: 1),
      cover: picture(200, 300),
    );
    expect(
      out['OEBPS/content.opf'],
      contains('<meta name="cover" content="img2"/>'),
    );
    expect(
      out['OEBPS/bili-cover.xhtml'],
      contains('<img src="images/000002.jpg"'),
    );
  });

  test('marks images, separators and punctuation in chapters', () async {
    await run();
    final c2 = out['OEBPS/chapter000002.xhtml']!;
    expect(c2, contains('<p>「嗶～！？」</p>'));
    expect(c2, contains('<p>他說：好</p>'));
    expect(c2, contains('<p class="bili-sep">'));
    expect(c2, contains('<div class="bili-illus"><img'));
  });

  test('a book without credits keeps its first chapter order', () async {
    await run();
    final c2 = out['OEBPS/chapter000002.xhtml']!;
    expect(c2.indexOf('bili-illus'), greaterThan(c2.indexOf('他說')));
  });

  group('fullWidthPunctuation', () {
    test('converts runs next to Chinese text', () {
      expect(fullWidthPunctuation('嗶～!? 」'), '嗶～！？」');
      expect(fullWidthPunctuation('……?'), '……？');
      expect(fullWidthPunctuation('作者:某人'), '作者：某人');
    });

    test('leaves Latin text, numbers and URLs alone', () {
      expect(fullWidthPunctuation('Hello, world!'), 'Hello, world!');
      expect(fullWidthPunctuation('1,000 與 10:30'), '1,000 與 10:30');
      expect(fullWidthPunctuation('http://a.cn'), 'http://a.cn');
    });
  });
}
