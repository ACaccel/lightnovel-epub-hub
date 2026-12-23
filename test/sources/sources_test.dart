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

  test('a source serves its own domains and their subdomains only', () {
    final site = sources[wenku8]!;
    expect(site.serves('wenku8.net'), isTrue);
    expect(site.serves('img.wenku8.com'), isTrue);
    expect(site.serves('WWW.Wenku8.NET'), isTrue);
    expect(site.serves('wenku8.net.evil.example'), isFalse);
    expect(site.serves('notwenku8.net'), isFalse);
    expect(site.serves('www.bilinovel.com'), isFalse);
    expect(site.serves(''), isFalse);
    // The referer and the book page are on the site they belong to.
    for (final s in sources.values) {
      expect(s.serves(Uri.parse(s.referer).host), isTrue);
      expect(s.serves(Uri.parse(s.bookUrl(1)).host), isTrue);
    }
  });

  test('a source\'s book URL is read back by parseBookRef', () {
    for (final s in sources.values) {
      expect(parseBookRef(s.bookUrl(123)), (source: s.id, id: 123));
    }
  });
}
