import 'package:lightnovel_epub_hub/catalog/book_ref.dart';
import 'package:lightnovel_epub_hub/sources/sources.dart';
import 'package:test/test.dart';

void main() {
  test('every source has a label, referer and book URL', () {
    expect(sources.keys, {bilinovel, wenku8});
    for (final s in sources.values) {
      expect(sources[s.id], same(s));
      expect(s.label, isNotEmpty);
      expect(s.referer, startsWith('https://'));
    }
    expect(
      sources[bilinovel]!.bookUrl(7),
      'https://www.bilinovel.com/novel/7.html',
    );
    expect(sources[wenku8]!.bookUrl(7), 'https://www.wenku8.net/book/7.htm');
  });

  test('isKnownSource accepts only registered ids', () {
    expect(isKnownSource('bilinovel'), isTrue);
    expect(isKnownSource('wenku8'), isTrue);
    expect(isKnownSource('Wenku8'), isFalse);
    expect(isKnownSource(''), isFalse);
  });

  test('a source\'s book URL is read back by parseBookRef', () {
    for (final s in sources.values) {
      expect(parseBookRef(s.bookUrl(123)), (source: s.id, id: 123));
    }
  });
}
