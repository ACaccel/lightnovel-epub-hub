import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:xml/xml.dart';

import '../catalog/normalize.dart';
import '../text/script.dart';

const _navigation = 'application/atom+xml;profile=opds-catalog;kind=navigation';
const _acquisition =
    'application/atom+xml;profile=opds-catalog;kind=acquisition';
const _openSearch = 'application/opensearchdescription+xml';
const _epub = 'application/epub+zip';
const _atomNs = 'http://www.w3.org/2005/Atom';
const _dcNs = 'http://purl.org/dc/terms/';
const _opdsNs = 'http://opds-spec.org/2010/catalog';

/// Files per feed of recent downloads.
const _recentLimit = 50;

/// Reads a library listing; see `Api.libraryBooks`.
typedef LibraryListing =
    Future<List<Map<String, Object?>>> Function({bool traditional});

/// OPDS 1.2 catalog of the library, so reader apps (Readest, KOReader,
/// Moon+ Reader) can browse it and download files directly.
///
/// Each script root is its own catalog (`/opds/tw`, `/opds/cn`) with the
/// names in that script; `/opds` lists the ones that hold files. Inside,
/// works, recent downloads, sources and search lead to acquisition feeds
/// whose entries are the library files.
class Opds {
  final LibraryListing library;

  /// Display name per source id.
  final Map<String, String> sourceLabels;
  final Future<List<String>> Function(List<String>) normalize;
  final DateTime Function() _now;

  /// Whether a work is shown with the cover from its site (under `/api/`).
  /// The read-only port does not serve those, so its catalog shows the cover
  /// embedded in the work's first listed file instead.
  final bool siteCovers;

  Opds({
    required this.library,
    required this.sourceLabels,
    this.siteCovers = true,
    Future<List<String>> Function(List<String>)? normalize,
    DateTime Function()? now,
  }) : normalize = normalize ?? normalizeAll,
       _now = now ?? DateTime.now;

  static const _scripts = {'tw': Script.traditional, 'cn': Script.simplified};

  Handler get handler {
    final r = Router()
      ..get('/opds', _root)
      ..get('/opds/<script>', _scriptRoot)
      ..get('/opds/<script>/recent', _recent)
      ..get('/opds/<script>/works', _works)
      ..get('/opds/<script>/works/<name>', _work)
      ..get('/opds/<script>/sources', _sources)
      ..get('/opds/<script>/sources/<source>', _source)
      ..get('/opds/<script>/search', _search)
      ..get('/opds/<script>/opensearch.xml', _openSearchDescription);
    return r.call;
  }

  Future<Response> _root(Request _) async {
    final all = await library();
    final present = {for (final b in all) b['script']};
    return _feed(
      path: '/opds',
      kind: _navigation,
      title: '輕小說 EPUB 匯流站',
      updated: _latest(all),
      entries: [
        for (final MapEntry(key: code, value: script) in _scripts.entries)
          if (present.contains(script.variant))
            _navEntry(
              id: code,
              title: script == Script.traditional ? '繁體書庫' : '简体书库',
              content: '${_files(all, script).length} 個檔案',
              href: '/opds/$code',
              kind: _navigation,
              updated: _latest(_books(all, script)),
            ),
      ],
    );
  }

  Future<Response> _scriptRoot(Request _, String code) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final books = await _scriptBooks(script);
    final tw = script == Script.traditional;
    final updated = _latest(books);
    return _feed(
      path: '/opds/$code',
      kind: _navigation,
      title: tw ? '繁體書庫' : '简体书库',
      updated: updated,
      search: code,
      newest: '/opds/$code/recent',
      entries: [
        _navEntry(
          id: '$code:recent',
          title: tw ? '最近下載' : '最近下载',
          content: tw ? '最新的 $_recentLimit 個檔案' : '最新的 $_recentLimit 个文件',
          href: '/opds/$code/recent',
          kind: _acquisition,
          updated: updated,
        ),
        _navEntry(
          id: '$code:works',
          title: '全部作品',
          content: '${books.length} 部',
          href: '/opds/$code/works',
          kind: _navigation,
          updated: updated,
        ),
        _navEntry(
          id: '$code:sources',
          title: tw ? '依來源' : '按来源',
          content: '',
          href: '/opds/$code/sources',
          kind: _navigation,
          updated: updated,
        ),
      ],
    );
  }

  Future<Response> _recent(Request _, String code) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final books = await _scriptBooks(script);
    final files = _filesOf(books)
      ..sort(
        (a, b) => '${b.file['createdAt']}'.compareTo('${a.file['createdAt']}'),
      );
    return _acquisitionFeed(
      code,
      path: '/opds/$code/recent',
      title: script == Script.traditional ? '最近下載' : '最近下载',
      files: files.take(_recentLimit).toList(),
    );
  }

  Future<Response> _works(Request _, String code) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final books = await _scriptBooks(script)
      ..sort((a, b) => '${a['bookTitle']}'.compareTo('${b['bookTitle']}'));
    final tw = script == Script.traditional;
    return _feed(
      path: '/opds/$code/works',
      kind: _navigation,
      title: '全部作品',
      updated: _latest(books),
      search: code,
      entries: [
        for (final b in books)
          _navEntry(
            id: '$code:work:${b['bookTitle']}',
            title: '${b['bookTitle']}',
            content: [
              if ('${b['author'] ?? ''}'.isNotEmpty) '${b['author']}',
              tw
                  ? '${(b['files'] as List).length} 個檔案'
                  : '${(b['files'] as List).length} 个文件',
            ].join(' · '),
            href:
                '/opds/$code/works/${Uri.encodeComponent('${b['bookTitle']}')}',
            kind: _acquisition,
            updated: _latest([b]),
            thumbnail: siteCovers
                ? '${b['cover']}'
                : switch (b['files']) {
                    [final Map<dynamic, dynamic> file, ...] =>
                      '${file['url']}/cover',
                    _ => null,
                  },
          ),
      ],
    );
  }

  Future<Response> _work(Request _, String code, String name) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final title = Uri.decodeComponent(name);
    final books = [
      for (final b in await _scriptBooks(script))
        if (b['bookTitle'] == title) b,
    ];
    if (books.isEmpty) return Response.notFound('');
    // Volume order: the file names carry the volume, so name order is
    // reading order for the usual 第N卷 naming.
    final files = _filesOf(books)
      ..sort((a, b) => '${a.file['name']}'.compareTo('${b.file['name']}'));
    return _acquisitionFeed(
      code,
      path: '/opds/$code/works/$name',
      title: title,
      files: files,
    );
  }

  Future<Response> _sources(Request _, String code) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final files = _filesOf(await _scriptBooks(script));
    final tw = script == Script.traditional;
    final bySource = <String, int>{};
    for (final f in files) {
      bySource.update('${f.file['source']}', (n) => n + 1, ifAbsent: () => 1);
    }
    return _feed(
      path: '/opds/$code/sources',
      kind: _navigation,
      title: tw ? '依來源' : '按来源',
      updated: _now(),
      search: code,
      entries: [
        for (final MapEntry(key: source, value: count) in bySource.entries)
          _navEntry(
            id: '$code:source:$source',
            title: sourceLabels[source] ?? source,
            content: tw ? '$count 個檔案' : '$count 个文件',
            href: '/opds/$code/sources/$source',
            kind: _acquisition,
            updated: _now(),
          ),
      ],
    );
  }

  Future<Response> _source(Request _, String code, String source) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final files = [
      for (final f in _filesOf(await _scriptBooks(script)))
        if (f.file['source'] == source) f,
    ]..sort((a, b) => '${a.file['name']}'.compareTo('${b.file['name']}'));
    if (files.isEmpty) return Response.notFound('');
    return _acquisitionFeed(
      code,
      path: '/opds/$code/sources/$source',
      title: sourceLabels[source] ?? source,
      files: files,
    );
  }

  /// Matches the query against titles and authors after the same
  /// normalization as the site search, so either script finds a book.
  Future<Response> _search(Request req, String code) async {
    final script = _scripts[code];
    if (script == null) return Response.notFound('');
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final books = await _scriptBooks(script);
    final keys = await normalize([
      q,
      for (final b in books) ...['${b['bookTitle']}', '${b['author'] ?? ''}'],
    ]);
    final query = keys.first;
    final hits = <Map<String, Object?>>[];
    for (var i = 0; i < books.length; i++) {
      final title = keys[1 + i * 2], author = keys[2 + i * 2];
      if (query.isNotEmpty &&
          (title.contains(query) ||
              (author.isNotEmpty && author.contains(query)))) {
        hits.add(books[i]);
      }
    }
    final files = _filesOf(hits)
      ..sort((a, b) => '${a.file['name']}'.compareTo('${b.file['name']}'));
    return _acquisitionFeed(
      code,
      path: '/opds/$code/search?q=${Uri.encodeQueryComponent(q)}',
      title: q,
      files: files,
    );
  }

  Response _openSearchDescription(Request _, String code) {
    if (!_scripts.containsKey(code)) return Response.notFound('');
    final b = XmlBuilder()..processing('xml', 'version="1.0" encoding="UTF-8"');
    b.element(
      'OpenSearchDescription',
      namespaceUris: {null: 'http://a9.com/-/spec/opensearch/1.1/'},
      nest: () {
        b.element('ShortName', nest: '書庫');
        b.element('Description', nest: '搜尋書名或作者');
        b.element('InputEncoding', nest: 'UTF-8');
        b.element('OutputEncoding', nest: 'UTF-8');
        b.element(
          'Url',
          attributes: {
            'type': _acquisition,
            'template': '/opds/$code/search?q={searchTerms}',
          },
        );
      },
    );
    return _xml(b, _openSearch);
  }

  Future<List<Map<String, Object?>>> _scriptBooks(Script script) async =>
      _books(await library(traditional: script == Script.traditional), script);

  static List<Map<String, Object?>> _books(
    List<Map<String, Object?>> all,
    Script script,
  ) => [
    for (final b in all)
      if (b['script'] == script.variant) b,
  ];

  static List<Object?> _files(List<Map<String, Object?>> all, Script script) =>
      [for (final b in _books(all, script)) ...(b['files'] as List)];

  static List<({Map<String, Object?> book, Map<String, Object?> file})>
  _filesOf(List<Map<String, Object?>> books) => [
    for (final b in books)
      for (final f in (b['files'] as List).cast<Map<String, Object?>>())
        (book: b, file: f),
  ];

  /// Newest file time of [books]; the epoch when there are none.
  DateTime _latest(List<Map<String, Object?>> books) {
    DateTime? latest;
    for (final b in books) {
      for (final f in (b['files'] as List).cast<Map<String, Object?>>()) {
        final t = DateTime.tryParse('${f['createdAt']}');
        if (t != null && (latest == null || t.isAfter(latest))) latest = t;
      }
    }
    return latest ?? DateTime.utc(1970);
  }

  Response _acquisitionFeed(
    String code, {
    required String path,
    required String title,
    required List<({Map<String, Object?> book, Map<String, Object?> file})>
    files,
  }) {
    final tw = code == 'tw';
    return _feed(
      path: path,
      kind: _acquisition,
      title: title,
      updated: _latestFile(files),
      search: code,
      entries: [
        for (final (:book, :file) in files)
          (XmlBuilder b) {
            b.element(
              'entry',
              nest: () {
                b.element('title', nest: '${file['name']}');
                b.element(
                  'id',
                  nest: 'urn:lightnovel-epub-hub:file:${file['id']}',
                );
                b.element('updated', nest: _iso(file['createdAt']));
                if ('${book['author'] ?? ''}'.isNotEmpty) {
                  b.element(
                    'author',
                    nest: () => b.element('name', nest: '${book['author']}'),
                  );
                }
                b.element(
                  'language',
                  namespaceUri: _dcNs,
                  nest: tw ? 'zh-Hant' : 'zh-Hans',
                );
                b.element(
                  'content',
                  attributes: {'type': 'text'},
                  nest: [
                    '${book['bookTitle']}',
                    (file['volumes'] as List).join('、'),
                    sourceLabels[file['source']] ?? '${file['source']}',
                    _size(file['size']),
                  ].where((s) => s.isNotEmpty).join(' · '),
                );
                // Each file links its own embedded cover; the site's cover
                // is the same for every volume of a work.
                for (final rel in [
                  'http://opds-spec.org/image',
                  'http://opds-spec.org/image/thumbnail',
                ]) {
                  b.element(
                    'link',
                    attributes: {
                      'rel': rel,
                      'href': '${file['url']}/cover',
                      'type': 'image/jpeg',
                    },
                  );
                }
                b.element(
                  'link',
                  attributes: {
                    'rel': 'http://opds-spec.org/acquisition',
                    'href': '${file['url']}',
                    'type': _epub,
                    if (file['size'] is int) 'length': '${file['size']}',
                  },
                );
              },
            );
          },
      ],
    );
  }

  DateTime _latestFile(
    List<({Map<String, Object?> book, Map<String, Object?> file})> files,
  ) {
    DateTime? latest;
    for (final (book: _, :file) in files) {
      final t = DateTime.tryParse('${file['createdAt']}');
      if (t != null && (latest == null || t.isAfter(latest))) latest = t;
    }
    return latest ?? DateTime.utc(1970);
  }

  void Function(XmlBuilder) _navEntry({
    required String id,
    required String title,
    required String content,
    required String href,
    required String kind,
    required DateTime updated,
    String? thumbnail,
  }) =>
      (b) => b.element(
        'entry',
        nest: () {
          b.element('title', nest: title);
          b.element('id', nest: 'urn:lightnovel-epub-hub:$id');
          b.element('updated', nest: updated.toUtc().toIso8601String());
          if (content.isNotEmpty) {
            b.element('content', attributes: {'type': 'text'}, nest: content);
          }
          if (thumbnail != null) {
            b.element(
              'link',
              attributes: {
                'rel': 'http://opds-spec.org/image/thumbnail',
                'href': thumbnail,
                'type': 'image/jpeg',
              },
            );
          }
          b.element(
            'link',
            attributes: {'rel': 'subsection', 'href': href, 'type': kind},
          );
        },
      );

  Response _feed({
    required String path,
    required String kind,
    required String title,
    required DateTime updated,
    required List<void Function(XmlBuilder)> entries,
    String? search,
    String? newest,
  }) {
    final b = XmlBuilder()..processing('xml', 'version="1.0" encoding="UTF-8"');
    b.element(
      'feed',
      namespaceUris: {null: _atomNs, 'dc': _dcNs, 'opds': _opdsNs},
      nest: () {
        b.element('id', nest: 'urn:lightnovel-epub-hub:$path');
        b.element('title', nest: title);
        b.element('updated', nest: updated.toUtc().toIso8601String());
        b.element(
          'author',
          nest: () => b.element('name', nest: 'lightnovel-epub-hub'),
        );
        b.element(
          'link',
          attributes: {'rel': 'self', 'href': path, 'type': kind},
        );
        b.element(
          'link',
          attributes: {'rel': 'start', 'href': '/opds', 'type': _navigation},
        );
        if (search != null) {
          b.element(
            'link',
            attributes: {
              'rel': 'search',
              'href': '/opds/$search/opensearch.xml',
              'type': _openSearch,
            },
          );
        }
        // Marks the newest files, so a reader that subscribes to this
        // catalog (Readest's auto download) follows only that feed instead
        // of crawling every work.
        if (newest != null) {
          b.element(
            'link',
            attributes: {
              'rel': 'http://opds-spec.org/sort/new',
              'href': newest,
              'type': _acquisition,
            },
          );
        }
        for (final entry in entries) {
          entry(b);
        }
      },
    );
    return _xml(b, kind);
  }

  static Response _xml(XmlBuilder b, String type) => Response.ok(
    b.buildDocument().toXmlString(),
    headers: {'Content-Type': '$type;charset=utf-8'},
  );

  static String _iso(Object? createdAt) =>
      (DateTime.tryParse('$createdAt') ?? DateTime.utc(1970))
          .toUtc()
          .toIso8601String();

  static String _size(Object? bytes) {
    if (bytes is! int || bytes <= 0) return '';
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    return '${(bytes / 1024).round()} KB';
  }
}
