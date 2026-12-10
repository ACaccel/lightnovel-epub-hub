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

    test('lists editions named with 轉自 before the other forms', () {
      final q = analyzeEpub(
        _epub({
          'OEBPS/chapter000001.xhtml': '<p>網譯版 某漢化組</p><p>正文</p>',
          'OEBPS/chapter000002.xhtml': '<p>臺版 轉自 天使動漫</p>',
        }),
      );
      expect(q.editions, [Edition.taiwan, Edition.fan]);
      expect(q.sources, ['某漢化組', '天使動漫']);
      expect(q.fanCredit, isFalse);
    });

    test('notices a fan translator credit', () {
      final q = analyzeEpub(
        _epub({'OEBPS/c.xhtml': '<p>第1話</p><p>翻譯：某人</p><p>正文</p>'}),
      );
      expect(q.editions, isEmpty);
      expect(q.fanCredit, isTrue);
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

  test('parseCredits reads credits without 轉自', () {
    // Credit forms seen in reposted files.
    final c = parseCredits(
      '轉載資訊\n臺版 轉載 深夜讀書會\n譯者：某人\n'
      '臺版 輕之國度×天使動漫錄入組\n轉載資訊\n網譯版\n作者：某人\n'
      '網譯版 兩面包夾漢化組\n翻譯：某人',
    );
    expect(c.editions, [Edition.taiwan]);
    expect(c.bareEditions, [Edition.taiwan, Edition.fan]);
    expect(c.groups, ['深夜讀書會', '輕之國度×天使動漫錄入組', '兩面包夾漢化組']);
  });

  test('parseCredits notices fan translator credits', () {
    for (final text in [
      '這是漫畫第十卷的附錄小說\n轉自 百度貼吧\n正文',
      '20.莉布拉把路堵住了過不去\n翻譯by誰取這爛名字\n正文',
      '41.野生的七曜出現了\n翻譯by sdo771(受丘)',
      '70.殺人女僕進化成殲滅女僕了\n惹事人茜卓(蘇茜)翻譯\n正文',
      '作者：某人\n翻譯：（貼吧ID ：某人）',
    ]) {
      final c = parseCredits(text);
      expect(c.fanCredit, isTrue, reason: text);
      expect([...c.editions, ...c.bareEditions], isEmpty, reason: text);
    }
    expect(parseCredits('轉自 百度貼吧').groups, ['百度貼吧']);
  });

  test('parseCredits ignores story text about translation', () {
    for (final text in [
      '雖然沒有多語言翻譯器的植入，但卻任何語言和文字都能聽說讀懂；',
      '「別讓我看起來像個廢物啊」（譯者：你看這個希羅就是遜啦）',
      '在一邊看書的女人實在看不下去了，當起了翻譯。',
      '他不是作家，而是一個翻譯',
      '請尊重翻譯、校對、修圖的辛勤勞動，未經允許嚴禁轉載！',
      '台版的翻譯比較好。',
      '網譯版本和台版不同，',
    ]) {
      final c = parseCredits(text);
      expect(c.fanCredit, isFalse, reason: text);
      expect([...c.editions, ...c.bareEditions], isEmpty, reason: text);
    }
  });

  test('inferEdition reads a fan credit by the book being a web novel', () {
    const fan = VolumeQuality(
      editions: [],
      sources: [],
      images: 0,
      missingImages: 0,
      fanCredit: true,
    );
    expect(inferEdition(fan, webNovel: false), Edition.fan);
    expect(inferEdition(fan, webNovel: true), Edition.web);
    const named = VolumeQuality(
      editions: [Edition.taiwan],
      sources: [],
      images: 0,
      missingImages: 0,
      fanCredit: true,
    );
    expect(inferEdition(named, webNovel: false), isNull);
    final kept = storedEditions(named, webNovel: false);
    expect(kept.editions, [Edition.taiwan]);
    expect(kept.inferred, isFalse);
    final guessed = storedEditions(fan, webNovel: true);
    expect(guessed.editions, [Edition.web]);
    expect(guessed.inferred, isTrue);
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
      fanCredit: true,
    );
    final back = VolumeQuality.fromJson(
      jsonDecode(jsonEncode(q.toJson())) as Map<String, Object?>,
    );
    expect(back.editions, q.editions);
    expect(back.sources, q.sources);
    expect(back.images, 3);
    expect(back.missingImages, 1);
    expect(back.fanCredit, isTrue);
    expect(VolumeQuality.fromJson(const {}).fanCredit, isFalse);
    expect(parseEditions('tw,bogus,web'), [Edition.taiwan, Edition.web]);
    expect(decodeSources(encodeSources(q.sources)), q.sources);
    expect(decodeSources(''), isEmpty);
  });
}
