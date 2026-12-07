import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:test/test.dart';

List<int> _epub(Map<String, String> pages) {
  final archive = Archive()
    ..add(ArchiveFile.bytes('mimetype', utf8.encode('application/epub+zip')));
  for (final e in pages.entries) {
    archive.add(
      ArchiveFile.bytes(
        e.key,
        utf8.encode(
          '<html xmlns="http://www.w3.org/1999/xhtml"><body>${e.value}'
          '</body></html>',
        ),
      ),
    );
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  group('analyzeEpub', () {
    test('reads editions, sources and image counts', () {
      final q = analyzeEpub(
        _epub({
          'OEBPS/bili-cover.xhtml': '<img src="images/000001.jpg"/>',
          'OEBPS/chapter000001.xhtml':
              '<img src="images/000001.jpg"/><img src="images/000002.jpg"/>',
          'OEBPS/chapter000002.xhtml':
              '<p>本文</p><img src="images/000002.jpg"/>'
              '<img src="https://img3.readpai.com/2/1/2.jpg"/>'
              "<img src='//img3.readpai.com/2/1/3.jpg'/>",
          'OEBPS/bili-credits.xhtml':
              '<p>臺版 轉自 輕之國度</p><p>譯者：某人</p>'
              '<p>网译版 转自 百度贴吧</p><p>臺版 轉自 輕之國度</p>'
              '<p>網譯版 轉自 輕小說文庫」</p>',
        }),
      );
      expect(q.editions, [Edition.taiwan, Edition.fan]);
      expect(q.sources, ['輕之國度', '百度贴吧', '輕小說文庫']);
      expect(q.images, 2);
      expect(q.missingImages, 2);
    });

    test('recognises the web serial edition', () {
      final q = analyzeEpub(
        _epub({'OEBPS/c.xhtml': '<p>網譯web版 轉自 百度貼吧</p><p>正文</p>'}),
      );
      expect(q.editions, [Edition.web]);
      expect(q.images, 0);
    });

    test('ignores prose that merely contains 轉自', () {
      final q = analyzeEpub(
        _epub({'OEBPS/c.xhtml': '<p>他扭轉自己的身體。</p><p>本篇轉自貼吧</p>'}),
      );
      expect(q.editions, isEmpty);
      expect(q.sources, isEmpty);
    });
  });

  test('parseCredits reads editions and groups from plain text', () {
    final c = parseCredits('台版 转自 轻之国度\n录入：某人\n网译web版 转自 百度贴吧。');
    expect(c.editions, [Edition.taiwan, Edition.web]);
    expect(c.groups, ['轻之国度', '百度贴吧']);
    expect(parseCredits('').editions, isEmpty);
  });

  test('isIllustrationChapter matches only illustration chapters', () {
    expect(isIllustrationChapter('插图'), isTrue);
    expect(isIllustrationChapter('彩页'), isTrue);
    expect(isIllustrationChapter('插圖'), isTrue);
    expect(isIllustrationChapter('＃385 光学迷彩算哪种遁啊'), isFalse);
    expect(isIllustrationChapter('第一话「后盾」'), isFalse);
  });

  test('quality survives the job protocol and database encodings', () {
    const q = VolumeQuality(
      editions: [Edition.fan, Edition.web],
      sources: ['輕之國度', '百度貼吧'],
      images: 3,
      missingImages: 1,
    );
    final back = VolumeQuality.fromJson(
      jsonDecode(jsonEncode(q.toJson())) as Map<String, Object?>,
    );
    expect(back.editions, q.editions);
    expect(back.sources, q.sources);
    expect(back.images, 3);
    expect(back.missingImages, 1);
    expect(parseEditions('tw,bogus,web'), [Edition.taiwan, Edition.web]);
    expect(decodeSources(encodeSources(q.sources)), q.sources);
    expect(decodeSources(''), isEmpty);
  });
}
