import 'dart:io';

import 'package:lightnovel_epub_hub/catalog/book_ref.dart';
import 'package:lightnovel_epub_hub/catalog/listing_parser.dart';
import 'package:test/test.dart';

void main() {
  group('parseListingPage', () {
    test('page 1', () {
      final page = parseListingPage(
        File('test/fixtures/bilinovel_lastupdate_p1.html').readAsStringSync(),
      );
      expect(page.entries, hasLength(30));
      expect(page.totalPages, 185);
      final e = page.entries.first;
      expect(e.id, 5600);
      expect(e.title, '在怪異管理局當文職人員活下去');
      expect(e.author, '무빵죽');
      expect(e.tags, ['悬疑', '恐怖', '后宫', '恋爱', '黑暗', '推理']);
      expect(e.status, '连载');
      expect(e.words, '25万');
      expect(e.rating, '9.9');
      expect(e.coverUrl, endsWith('/5600s.jpg?1796492966'));
      expect(e.intro, startsWith('一個充斥著怪異'));
      expect(page.entries[1].tags, ['校园', '青春', '恋爱', '青梅竹马']);
    });

    test('last page', () {
      final page = parseListingPage(
        File('test/fixtures/bilinovel_lastupdate_last.html').readAsStringSync(),
      );
      expect(page.entries, hasLength(4));
      expect(page.totalPages, 185);
    });

    test('tolerates garbage', () {
      final page = parseListingPage('<html><li class="book-li"></li></html>');
      expect(page.entries, isEmpty);
      expect(page.totalPages, isNull);
    });
  });

  group('parseBookRef', () {
    test('accepts', () {
      for (final u in [
        'https://www.bilinovel.com/novel/5600.html',
        'https://www.bilinovel.net/novel/5600/catalog',
        'https://tw.linovelib.com/novel/5600/12345.html',
        'https://w.linovelib.com/novel/5600/12345_2.html',
        'https://www.linovelib.com/download/5600.html',
        'http://linovelib.com/novel/5600.html?x=1',
      ]) {
        expect(parseBookRef(u), (source: 'bilinovel', id: 5600), reason: u);
      }
      for (final u in [
        'https://www.wenku8.net/book/1973.htm',
        'https://www.wenku8.net/novel/1/1973/index.htm',
        'https://www.wenku8.net/novel/1/1973/69588.htm',
        'https://www.wenku8.net/modules/article/articleinfo.php?id=1973',
      ]) {
        expect(parseBookRef(u), (source: 'wenku8', id: 1973), reason: u);
      }
    });

    test('rejects', () {
      for (final u in [
        '',
        '5600',
        ' 12 ',
        '0',
        '-5',
        'abc',
        '三体',
        'https://example.com/novel/5600.html',
        'https://evilbilinovel.com/novel/5600.html',
        'https://www.bilinovel.com/wenku/1.html',
      ]) {
        expect(parseBookRef(u), isNull, reason: u);
      }
    });
  });
}
