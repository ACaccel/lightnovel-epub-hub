import 'package:lightnovel_epub_hub/library/library_book.dart';
import 'package:lightnovel_epub_hub/web/opds.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

const _atom = 'http://www.w3.org/2005/Atom';

LibraryFile _file(
  int id,
  String name,
  String createdAt, {
  String source = 'bilinovel',
  List<String> volumes = const ['第1卷'],
  int size = 2097152,
}) => LibraryFile(
  id: id,
  source: source,
  sourceLabel: source,
  volumes: volumes,
  variant: 'tw',
  merged: false,
  size: size,
  createdAt: createdAt,
  quality: null,
  name: name,
  path: '$name.epub',
);

LibraryBook _book(
  String key,
  String script,
  String source,
  int bookId, {
  required String author,
  required List<LibraryFile> files,
}) => LibraryBook(
  key: key,
  script: script,
  source: source,
  bookId: bookId,
  bookTitle: key.split('/').last,
  refs: ['$source:$bookId'],
  author: author,
  files: files,
);

/// What `LibraryListing.books` returns; [traditional] says which names it gives.
List<LibraryBook> _library({required bool traditional}) => [
  _book(
    '繁體/魔法禁書目錄',
    'tw',
    'bilinovel',
    1,
    author: traditional ? '鎌池和馬' : '镰池和马',
    files: [
      _file(2, '魔法禁書目錄 第2卷', '2026-12-02T00:00:00Z'),
      _file(1, '魔法禁書目錄 第1卷', '2026-12-01T00:00:00Z'),
    ],
  ),
  _book(
    '繁體/無職轉生',
    'tw',
    'wenku8',
    7,
    author: '',
    files: [
      _file(3, '無職轉生 第1卷［台版・輕庫］', '2026-12-03T00:00:00Z', source: 'wenku8'),
    ],
  ),
  _book(
    '简体/魔法禁书目录',
    'original',
    'bilinovel',
    1,
    author: traditional ? '鎌池和馬' : '镰池和马',
    files: [_file(4, '魔法禁书目录 第1卷', '2026-12-04T00:00:00Z')],
  ),
];

void main() {
  late Opds opds;
  late List<bool> asked;

  setUp(() {
    asked = [];
    opds = Opds(
      library: ({bool traditional = true}) async {
        asked.add(traditional);
        return _library(traditional: traditional);
      },
      sourceLabels: const {'bilinovel': '嗶哩輕小說', 'wenku8': '輕小說文庫'},
      // Folds the two scripts' forms used here, as OpenCC would.
      normalize: (inputs) async => [
        for (final s in inputs)
          s.toLowerCase().replaceAll('禁書', '禁书').replaceAll('錄', '录'),
      ],
      now: () => DateTime.utc(2026, 12, 9),
    );
  });

  Future<(Response, XmlDocument)> get(String path) async {
    final res = await opds.handler(
      Request('GET', Uri.parse('http://localhost$path')),
    );
    expect(res.statusCode, 200, reason: path);
    return (res, XmlDocument.parse(await res.readAsString()));
  }

  Iterable<XmlElement> entries(XmlDocument doc) =>
      doc.rootElement.findElements('entry', namespaceUri: _atom);

  String? link(XmlElement e, String rel) => e
      .findElements('link', namespaceUri: _atom)
      .where((l) => l.getAttribute('rel') == rel)
      .firstOrNull
      ?.getAttribute('href');

  String title(XmlElement e) =>
      e.findElements('title', namespaceUri: _atom).single.innerText;

  test('the root lists each script that holds files', () async {
    final (res, doc) = await get('/opds');
    expect(
      res.headers['content-type'],
      'application/atom+xml;profile=opds-catalog;kind=navigation;charset=utf-8',
    );
    expect(doc.rootElement.name.local, 'feed');
    expect(doc.rootElement.namespaceUri, _atom);
    expect([for (final e in entries(doc)) title(e)], ['繁體書庫', '简体书库']);
    expect(
      [for (final e in entries(doc)) link(e, 'subsection')],
      ['/opds/tw', '/opds/cn'],
    );
    expect(link(doc.rootElement, 'start'), '/opds');
  });

  test('a script catalog leads to recent, works and sources', () async {
    final (_, doc) = await get('/opds/tw');
    expect(
      [for (final e in entries(doc)) link(e, 'subsection')],
      ['/opds/tw/recent', '/opds/tw/works', '/opds/tw/sources'],
    );
    expect(link(doc.rootElement, 'search'), '/opds/tw/opensearch.xml');
    expect(
      link(doc.rootElement, 'http://opds-spec.org/sort/new'),
      '/opds/tw/recent',
    );
  });

  test('recent lists the files of that script newest first', () async {
    final (res, doc) = await get('/opds/tw/recent');
    expect(res.headers['content-type'], contains('kind=acquisition'));
    final list = entries(doc).toList();
    expect(
      [for (final e in list) title(e)],
      ['無職轉生 第1卷［台版・輕庫］', '魔法禁書目錄 第2卷', '魔法禁書目錄 第1卷'],
    );
    final first = list[1];
    expect(link(first, 'http://opds-spec.org/acquisition'), '/files/2');
    expect(
      first
          .findElements('link', namespaceUri: _atom)
          .firstWhere(
            (l) => l.getAttribute('rel') == 'http://opds-spec.org/acquisition',
          )
          .getAttribute('type'),
      'application/epub+zip',
    );
    expect(link(first, 'http://opds-spec.org/image'), '/files/2/cover');
    expect(
      link(first, 'http://opds-spec.org/image/thumbnail'),
      '/files/2/cover',
    );
    expect(
      first.findElements('author', namespaceUri: _atom).single.innerText,
      '鎌池和馬',
    );
    expect(
      first
          .findElements('language', namespaceUri: 'http://purl.org/dc/terms/')
          .single
          .innerText,
      'zh-Hant',
    );
    expect(
      first.findElements('content', namespaceUri: _atom).single.innerText,
      '魔法禁書目錄 · 第1卷 · 嗶哩輕小說 · 2.0 MB',
    );
    // A book without an author has no author element.
    expect(list.first.findElements('author', namespaceUri: _atom), isEmpty);
    expect(asked, [true]);
  });

  test('the 简体 catalog uses the names as the sites wrote them', () async {
    final (_, doc) = await get('/opds/cn/recent');
    final only = entries(doc).single;
    expect(title(only), '魔法禁书目录 第1卷');
    expect(
      only.findElements('author', namespaceUri: _atom).single.innerText,
      '镰池和马',
    );
    expect(asked, [false]);
  });

  test('works lead to the files of one work in volume order', () async {
    final (_, doc) = await get('/opds/tw/works');
    final works = entries(doc).toList();
    expect([for (final e in works) title(e)], ['無職轉生', '魔法禁書目錄']);
    expect(
      link(works.last, 'http://opds-spec.org/image/thumbnail'),
      '/api/covers/bilinovel/1',
    );
    final href = link(works.last, 'subsection')!;
    expect(href, '/opds/tw/works/${Uri.encodeComponent('魔法禁書目錄')}');

    final (_, work) = await get(href);
    expect(
      work.rootElement
          .findElements('title', namespaceUri: _atom)
          .single
          .innerText,
      '魔法禁書目錄',
    );
    expect(
      [for (final e in entries(work)) title(e)],
      ['魔法禁書目錄 第1卷', '魔法禁書目錄 第2卷'],
    );
  });

  test('sources split the files by site', () async {
    final (_, doc) = await get('/opds/tw/sources');
    expect([for (final e in entries(doc)) title(e)], ['嗶哩輕小說', '輕小說文庫']);
    final (_, wenku8) = await get('/opds/tw/sources/wenku8');
    expect([for (final e in entries(wenku8)) title(e)], ['無職轉生 第1卷［台版・輕庫］']);
  });

  test('search matches titles in either script', () async {
    final (_, doc) = await get(
      '/opds/tw/search?q=${Uri.encodeQueryComponent('禁书目录')}',
    );
    expect(
      [for (final e in entries(doc)) title(e)],
      ['魔法禁書目錄 第1卷', '魔法禁書目錄 第2卷'],
    );
    final (_, none) = await get('/opds/tw/search?q=');
    expect(entries(none), isEmpty);
  });

  test('opensearch points at the script search', () async {
    final (res, doc) = await get('/opds/cn/opensearch.xml');
    expect(
      res.headers['content-type'],
      startsWith('application/opensearchdescription+xml'),
    );
    expect(
      doc.rootElement.findAllElements('Url').single.getAttribute('template'),
      '/opds/cn/search?q={searchTerms}',
    );
  });

  test('unknown scripts, works and sources are not found', () async {
    for (final path in [
      '/opds/jp',
      '/opds/tw/works/${Uri.encodeComponent('不存在')}',
      '/opds/tw/sources/esjzone',
    ]) {
      final res = await opds.handler(
        Request('GET', Uri.parse('http://localhost$path')),
      );
      expect(res.statusCode, 404, reason: path);
    }
  });
}
