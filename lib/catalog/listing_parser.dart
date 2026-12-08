import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// One book card on a `wenku/lastupdate` listing page.
class ListingEntry {
  final int id;
  final String title;
  final String author;
  final List<String> tags;
  final String status;
  final String words;
  final String rating;
  final String intro;
  final String coverUrl;

  const ListingEntry({
    required this.id,
    required this.title,
    this.author = '',
    this.tags = const [],
    this.status = '',
    this.words = '',
    this.rating = '',
    this.intro = '',
    this.coverUrl = '',
  });
}

class ListingPage {
  final List<ListingEntry> entries;
  final int? totalPages;

  const ListingPage(this.entries, this.totalPages);
}

final _bookHref = RegExp(r'/novel/(\d+)\.html');
// lastupdate_{tags}_{full}_{anime}_{region}_{sort}_{type}_{words}_{page}_{update}
final _pageLink = RegExp(
  r'lastupdate_[\d-]+_\d+_\d+_\d+_\d+_\d+_\d+_(\d+)_\d+\.html',
);

/// Parses a listing page; cards without a usable book link are skipped and
/// missing fields default to empty strings.
ListingPage parseListingPage(String html) {
  final doc = html_parser.parse(html);
  final entries = <ListingEntry>[];
  for (final li in doc.querySelectorAll('li.book-li')) {
    final href = li.querySelector('a[href]')?.attributes['href'] ?? '';
    final match = _bookHref.firstMatch(href);
    if (match == null) continue;
    final title = _text(li.querySelector('h4.book-title'));
    if (title.isEmpty) continue;
    final authorEl = li.querySelector('span.book-author');
    entries.add(
      ListingEntry(
        id: int.parse(match.group(1)!),
        title: title,
        author: _ownText(authorEl),
        tags: _text(
          li.querySelector('em.tag-small.yellow'),
        ).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList(),
        status: _text(li.querySelector('em.tag-small.red')),
        words: _text(li.querySelector('em.tag-small.blue')),
        rating: _text(li.querySelector('span.corner em')),
        intro: _text(li.querySelector('p.book-desc')),
        coverUrl:
            li.querySelector('img[data-src]')?.attributes['data-src'] ?? '',
      ),
    );
  }

  int? total;
  for (final a in doc.querySelectorAll('a[href]')) {
    final m = _pageLink.firstMatch(a.attributes['href']!);
    if (m == null) continue;
    final n = int.parse(m.group(1)!);
    if (total == null || n > total) total = n;
  }
  return ListingPage(entries, total);
}

String _text(Element? e) => e?.text.trim() ?? '';

/// Text nodes directly under [e], skipping child elements such as the icon svg.
String _ownText(Element? e) {
  if (e == null) return '';
  return e.nodes.whereType<Text>().map((t) => t.text).join().trim();
}
