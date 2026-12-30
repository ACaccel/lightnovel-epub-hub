import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lightnovel_epub_hub/catalog/source_indexer.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/follow/follow_checker.dart';
import 'package:lightnovel_epub_hub/health/source_health.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:lightnovel_epub_hub/library/location.dart';
import 'package:lightnovel_epub_hub/probe/probe_service.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
import 'package:lightnovel_epub_hub/text/display_text.dart';
import 'package:lightnovel_epub_hub/transfer/transfer.dart';
import 'package:lightnovel_epub_hub/update/app_update.dart';
import 'package:lightnovel_epub_hub/update/upstream_check.dart';
import 'package:lightnovel_epub_hub/web/api.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// Engine stand-in: `info <id>` prints `info-<id>.json` from its directory
/// and fails for any other id, as a real engine does for a missing book.
/// While a file `hold` is in its directory it writes `asked` and waits.
const _engineProgram = r'''
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length == 2 && args[0] == 'info') {
    final dir = Platform.environment['ENGINE_DIR']!;
    if (File('$dir/hold').existsSync()) {
      File('$dir/asked').createSync();
      // Bounded, so a failed test leaves no engine behind.
      for (var i = 0; i < 1000 && File('$dir/hold').existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
    final f = File('$dir/info-${args[1]}.json');
    if (f.existsSync()) {
      stdout.add(f.readAsBytesSync());
    } else {
      stdout.add(utf8.encode('{"error":"找不到书"}\n'));
      exitCode = 2;
    }
    return;
  }
  exitCode = 64;
}
''';

const _toTraditional = {'书': '書', '卷': '卷', '第': '第', '简': '簡', '体': '體'};

Future<List<String>> _fakeConvert(List<String> inputs) async => [
  for (final s in inputs) s.split('').map((c) => _toTraditional[c] ?? c).join(),
];

class _FakeIndexer implements SourceIndexer {
  @override
  final String source;
  _FakeIndexer(this.source);

  @override
  IndexStatus get status => IndexStatus(
    state: IndexState.idle,
    pagesDone: 3,
    pagesTotal: 3,
    bookCount: 7,
    lastUpdated: DateTime.utc(2026, 12, 1),
  );

  @override
  Future<void> ensureFresh() async {}
}

Map<String, Object?> _info(
  int id,
  String title,
  List<String> volumes, {
  bool blocked = false,
  String status = '连载',
}) => {
  'id': '$id',
  'title': title,
  'author': '某',
  'status': status,
  'tags': ['奇幻', ''],
  'publisher': '出版社',
  'description': '简介',
  'coverUrl': 'https://www.bilinovel.com/files/article/image/$id.jpg',
  'blocked': blocked,
  'volumes': [
    for (final (i, v) in volumes.indexed)
      {'name': v, 'chapterCount': 3 + i, 'key': 'k$id-$i'},
  ],
};

/// A minimal valid EPUB with one Simplified chapter.
List<int> _epub() {
  final files = <String, String>{
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml':
        '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
        '<rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
    'OEBPS/content.opf':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'unique-identifier="bookId" version="3.0"><metadata>'
        '<dc:identifier id="bookId">uuid-1</dc:identifier>'
        '<dc:language>zh-CN</dc:language><dc:title>这是一个关于龙的故事</dc:title>'
        '</metadata><manifest><item id="c1" href="c1.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
    'OEBPS/c1.xhtml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>章</title>'
        '</head><body><p>这是一个关于龙与勇者的故事，他们学习了很多东西。</p></body></html>',
  };
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile.bytes(e.key, utf8.encode(e.value)));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  late Database db;
  late Directory tmp;
  late Directory engineDir;
  late JobRunner runner;
  late ProbeService probes;
  late SourceHealth health;
  late Api api;
  late List<Uri> coverRequests;
  // Addresses the cover host answers with a redirect, and where to.
  late Map<String, String> coverRedirects;
  var coverStatus = 200;
  List<int> coverBody = const [];
  Map<String, String> coverHeaders = const {};

  void writeInfo(int id, Map<String, Object?> info) => File(
    p.join(engineDir.path, 'info-$id.json'),
  ).writeAsStringSync(jsonEncode(info));

  void addBook(
    String source,
    int id,
    String title, {
    String author = '某',
    String workKey = '',
    bool blocked = false,
    String coverUrl = '',
    int rank = 1,
  }) => db.execute(
    'INSERT INTO books (source, id, title, title_norm, author, author_norm, '
    'tags, tags_norm, status, work_key, blocked, cover_url, update_rank, '
    "indexed_at) VALUES (?, ?, ?, ?, ?, ?, '奇幻 冒险', '奇幻冒险', '连载中', "
    "?, ?, ?, ?, 'x')",
    [
      source,
      id,
      title,
      title,
      author,
      author,
      workKey,
      blocked ? 1 : 0,
      coverUrl,
      rank,
    ],
  );

  int addDownload({
    String source = 'bilinovel',
    int bookId = 101,
    String title = '书',
    String volume = '第1卷',
    String path = '繁體/书/书 第1卷.epub',
    String variant = 'tw',
    bool merged = false,
    bool withFile = true,
    int? images,
    String editions = '',
    String created = '2026-12-01T00:00:00Z',
    List<int>? bytes,
  }) {
    if (withFile) {
      final f = File(p.join(runner.libraryDir, path))
        ..parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes ?? utf8.encode('epub:$path'));
    }
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, merged, file_path, file_size, '
      'created_at, editions, sources, images, missing_images) '
      "VALUES (?, ?, ?, ?, 'k', 3, ?, ?, ?, 10, ?, ?, '台版 轉自 某組', ?, 1)",
      [
        source,
        bookId,
        title,
        volume,
        variant,
        merged ? 1 : 0,
        path,
        created,
        editions,
        images,
      ],
    );
    return db.lastInsertRowId;
  }

  int addJob(
    String status, {
    List<String> volumes = const ['第1卷'],
    bool merge = false,
  }) {
    db.execute(
      'INSERT INTO jobs (source, book_id, book_title, volumes_json, merge, '
      'traditional, origin, status, created_at, queue_pos, message) '
      "VALUES ('bilinovel', 101, '书', ?, ?, 1, 'manual', ?, ?, "
      "(SELECT COALESCE(MAX(queue_pos), 0) + 1 FROM jobs), 'direct')",
      [jsonEncode(volumes), merge ? 1 : 0, status, nowIso()],
    );
    return db.lastInsertRowId;
  }

  Future<Response> call(String method, String path, {Object? body}) =>
      Future.sync(
        () => api.handler(
          Request(
            method,
            Uri.parse('http://localhost$path'),
            body: body is String || body is Uint8List
                ? body
                : (body == null ? '' : jsonEncode(body)),
          ),
        ),
      );

  Future<Map<String, Object?>> json(
    String method,
    String path, {
    Object? body,
    int status = 200,
  }) async {
    final res = await call(method, path, body: body);
    final text = await res.readAsString();
    expect(res.statusCode, status, reason: text);
    expect(res.headers['content-type'], 'application/json; charset=utf-8');
    return jsonDecode(text) as Map<String, Object?>;
  }

  /// Waits until the runner has nothing queued or running, so the temporary
  /// directory can be removed safely.
  Future<void> idle() async {
    for (var i = 0; i < 200; i++) {
      final n = db
          .select(
            "SELECT COUNT(*) c FROM jobs WHERE status IN ('queued','running') "
            "AND message != 'direct'",
          )
          .first['c'];
      if (n == 0) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('jobs did not settle');
  }

  late List<String> engineCommand;
  setUpAll(() async => engineCommand = await dartProgram(_engineProgram));

  setUp(() {
    db = openMemoryDatabase();
    tmp = Directory.systemTemp.createTempSync('api_test');
    engineDir = Directory(p.join(tmp.path, 'engines', 'fake'))
      ..createSync(recursive: true);
    final manifest = {
      'id': 'fake',
      'name': 'Fake engine',
      'sources': ['bilinovel', 'wenku8'],
      'upstream': {'repo': 'r', 'ref': 'v9', 'license': 'MIT'},
      'runtime': 'dart',
      'command': engineCommand,
      'capabilities': ['info', 'download', 'inspect'],
    };
    File(
      p.join(engineDir.path, 'engine.json'),
    ).writeAsStringSync(jsonEncode(manifest));
    final registry = EngineRegistry.load(p.join(tmp.path, 'engines'));
    // No engine directory for jobs: a started job fails at once instead of
    // spawning a process.
    runner = JobRunner(
      db,
      dataDir: tmp.path,
      // Never started: without an engine directory a job fails before
      // it spawns a process.
      command: const JobCommand('no-job-process'),
      engineDir: (_) => null,
    );
    probes = ProbeService(
      store: ProbeStore(db),
      inspect: (source, id, volumes) => Stream.fromIterable([
        for (final v in volumes)
          VolumeInspection(volume: v, creditLines: const [], illustrations: 2),
      ]),
      supports: (_) => true,
      backoff: const Duration(milliseconds: 1),
      batchGap: Duration.zero,
    );
    coverRequests = [];
    coverRedirects = {};
    coverStatus = 200;
    coverBody = const [0x89, 0x50, 0x4E, 0x47, 1, 2, 3];
    coverHeaders = const {};
    api = http.runWithClient(
      () => Api(
        db: db,
        dataDir: tmp.path,
        indexers: {
          'bilinovel': _FakeIndexer('bilinovel'),
          'wenku8': _FakeIndexer('wenku8'),
        },
        engines: registry,
        runner: runner,
        follows: FollowChecker(
          db,
          fetchNovel: (source, id) => registry.require(source).info(id),
          runner: runner,
          spacing: Duration.zero,
          busySpacing: Duration.zero,
        ),
        upstream: UpstreamCheck(
          db,
          targets: const [
            UpstreamTarget(
              engine: 'fake',
              name: 'Fake engine',
              repo: 'https://github.com/example/fake',
              current: 'v0.2.52',
            ),
          ],
          enabled: false,
        ),
        probes: probes,
        health: health = SourceHealth(
          db,
          sources: const ['bilinovel', 'wenku8'],
          check: (_) async {},
        ),
        transfer: Transfer(
          db,
          dataDir: tmp.path,
          busy: () => runner.busy,
          afterImport: () async => runner.start(),
        ),
        display: DisplayText(convert: _fakeConvert),
      ),
      () => MockClient((req) async {
        coverRequests.add(req.url);
        if (coverRedirects['${req.url}'] case final location?) {
          return http.Response('', 302, headers: {'location': location});
        }
        return http.Response.bytes(
          coverBody,
          coverStatus,
          headers: coverHeaders,
        );
      }),
    );
  });

  tearDown(() async {
    await idle();
    for (var i = 0; i < 100; i++) {
      if (!probes.status('bilinovel:101').running) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('routing', () {
    test('unknown API paths answer a JSON 404', () async {
      expect(
        await json('GET', '/api/nothing', status: 404),
        containsPair('error', isA<String>()),
      );
      // Ids must be numeric.
      await json('GET', '/api/jobs/abc/log', status: 404);
      await json('GET', '/api/books/bilinovel/abc', status: 404);
    });

    test('a request body that is not JSON is a 400', () async {
      final body = await json(
        'PUT',
        '/api/settings',
        body: 'not json',
        status: 400,
      );
      expect(body, {'error': isA<String>()});
    });

    test('a body that is not UTF-8 is a 400', () async {
      await json(
        'PUT',
        '/api/settings',
        body: Uint8List.fromList([0x7B, 0xFF, 0xFE, 0x7D]),
        status: 400,
      );
    });

    test('a JSON body over the limit is a 413', () async {
      final big = '{"defaultMerge":true,"pad":"${'a' * maxJsonBodyBytes}"}';
      final stated = await json('PUT', '/api/settings', body: big, status: 413);
      expect(stated, {'error': isA<String>()});
      // Sent in chunks, without a stated length.
      final chunk = Uint8List(64 * 1024);
      final streamed = await api.handler(
        Request(
          'PUT',
          Uri.parse('http://localhost/api/settings'),
          body: Stream.fromIterable([for (var i = 0; i < 17; i++) chunk]),
        ),
      );
      expect(streamed.statusCode, 413);
      // Neither changed anything, and a body at the limit is still read.
      expect((await json('GET', '/api/status'))['settings'], {
        'defaultMerge': false,
      });
      final atLimit =
          '{"defaultMerge":true,"pad":"${'a' * (maxJsonBodyBytes - 30)}"}';
      expect(utf8.encode(atLimit).length, lessThanOrEqualTo(maxJsonBodyBytes));
      expect(await json('PUT', '/api/settings', body: atLimit), {
        'defaultMerge': true,
      });
    });

    test('a JSON body that is not an object is treated as empty', () async {
      expect(await json('PUT', '/api/settings', body: [1, 2]), {
        'defaultMerge': false,
      });
    });

    test('another website cannot change state', () async {
      Future<int> send(String method, String path, String? site) async {
        final res = await api.handler(
          Request(
            method,
            Uri.parse('http://localhost$path'),
            headers: {'sec-fetch-site': ?site},
            body: method == 'GET' ? null : '{}',
          ),
        );
        return res.statusCode;
      }

      expect(await send('POST', '/api/jobs/cancel-all', 'cross-site'), 403);
      expect(await send('PUT', '/api/settings', 'cross-site'), 403);
      expect(await send('PUT', '/api/settings', 'same-site'), 403);
      expect(await send('PUT', '/api/settings', 'same-origin'), 200);
      expect(await send('PUT', '/api/settings', 'none'), 200);
      expect(await send('PUT', '/api/settings', null), 200);
      // API reads too: exports and ZIPs are GETs that fill the disk.
      expect(await send('GET', '/api/export?files=1', 'cross-site'), 403);
      expect(await send('GET', '/api/library/zip?ids=1', 'same-site'), 403);
      expect(await send('GET', '/api/status', 'cross-site'), 403);
      expect(await send('GET', '/api/status', 'same-origin'), 200);
      expect(await send('GET', '/api/status', 'none'), 200);
      expect(await send('GET', '/api/status', null), 200);
      // Reader apps and other sites' links still reach the files.
      final id = addDownload();
      expect(await send('GET', '/files/$id', 'cross-site'), 200);
      // The refused export never ran.
      expect(Directory(p.join(tmp.path, 'transfer')).existsSync(), isFalse);
    });

    test('ids too long for an int are unknown paths', () async {
      const huge = '99999999999999999999';
      await json('GET', '/api/books/bilinovel/$huge', status: 404);
      await json('POST', '/api/jobs/$huge/cancel', status: 404);
      await json('DELETE', '/api/follows/bilinovel/$huge', status: 404);
      expect((await call('GET', '/files/$huge')).statusCode, 404);
    });

    test('fields of the wrong type are a 400, not a crash', () async {
      for (final (method, path, body) in <(String, String, Object)>[
        ('POST', '/api/jobs', {'bookId': 1, 'volumes': 'all'}),
        ('POST', '/api/jobs', {'bookId': 1, 'source': 7, 'volumes': 'x'}),
        ('POST', '/api/jobs/clear', {'statuses': 'failed'}),
        ('POST', '/api/books/bilinovel/1/link', {'otherSource': 3}),
      ]) {
        final e = await json(method, path, body: body, status: 400);
        expect(e['error'], isA<String>(), reason: '$path $body');
      }
    });
  });

  group('status and settings', () {
    test('status reports indexes, engines, counts and settings', () async {
      addJob('queued');
      addJob('done');
      db.execute(
        "INSERT INTO follows (source, book_id, book_title, has_update) "
        "VALUES ('bilinovel', 1, 'a', 1), ('bilinovel', 2, 'b', 0)",
      );
      final s = await json('GET', '/api/status');
      expect(s['counts'], {'activeJobs': 1, 'followUpdates': 1});
      expect(s['settings'], {'defaultMerge': false});
      expect(s['sources'], {'bilinovel': '嗶哩輕小說', 'wenku8': '輕小說文庫'});
      expect(s['engines'], [
        {
          'id': 'fake',
          'name': 'Fake engine',
          'sources': ['bilinovel', 'wenku8'],
          'ref': 'v9',
        },
      ]);
      final indexes = s['indexes'] as Map;
      expect(indexes.keys, {'bilinovel', 'wenku8'});
      expect(indexes['wenku8'], {
        'label': '輕小說文庫',
        'state': 'idle',
        'pagesDone': 3,
        'pagesTotal': 3,
        'bookCount': 7,
        'lastUpdated': '2026-12-01T00:00:00.000Z',
      });
      expect((s['upstream'] as Map)['current'], 'v0.2.52');
      expect(s['health'], {
        'bilinovel': {'ok': true, 'since': null, 'checkedAt': null},
        'wenku8': {'ok': true, 'since': null, 'checkedAt': null},
      });

      // A failing source shows in the body; the status code stays 200.
      for (var i = 0; i < 5; i++) {
        health.report('wenku8', error: 'HTTP 503');
      }
      final failing = (await json('GET', '/api/status'))['health'] as Map;
      expect(failing['wenku8'], containsPair('ok', false));
      expect(failing['wenku8'], containsPair('reason', 'HTTP 503'));
      expect(failing['bilinovel'], containsPair('ok', true));
      await idle();
    });

    test('settings accept booleans only and persist', () async {
      expect(await json('PUT', '/api/settings', body: {'defaultMerge': true}), {
        'defaultMerge': true,
      });
      // A wrong type or an unknown key changes nothing.
      expect(
        await json(
          'PUT',
          '/api/settings',
          body: {'defaultMerge': 'false', 'other': true},
        ),
        {'defaultMerge': true},
      );
      expect((await json('GET', '/api/status'))['settings'], {
        'defaultMerge': true,
      });
    });
  });

  group('search', () {
    test('an empty query lists nothing', () async {
      expect(await json('GET', '/api/search?q=%20'), {
        'type': 'results',
        'items': [],
      });
      expect(await json('GET', '/api/search'), {
        'type': 'results',
        'items': [],
      });
    });

    test('a book URL resolves to the book', () async {
      final q = Uri.encodeQueryComponent('https://www.wenku8.net/book/55.htm');
      expect(await json('GET', '/api/search?q=$q'), {
        'type': 'book',
        'source': 'wenku8',
        'id': 55,
      });
    });

    test('results are one entry per work with every source', () async {
      addBook('bilinovel', 101, '魔女之书', workKey: '魔女之书');
      addBook('wenku8', 201, '魔女之书', workKey: '魔女之书', blocked: true);
      addBook('bilinovel', 102, '另一本魔女', workKey: '另一本魔女');
      final r = await json('GET', '/api/search?q=${Uri.encodeComponent('魔女')}');
      final items = (r['items'] as List).cast<Map>();
      expect(items, hasLength(2));
      final first = items.first;
      expect(first['id'], 101);
      expect(first['title'], '魔女之書');
      expect(first['tags'], ['奇幻', '冒险']);
      expect(first['cover'], '/api/covers/bilinovel/101');
      expect(first['sources'], [
        {'source': 'bilinovel', 'id': 101, 'label': '嗶哩輕小說', 'blocked': false},
        {'source': 'wenku8', 'id': 201, 'label': '輕小說文庫', 'blocked': true},
      ]);
      expect((items[1]['sources'] as List), hasLength(1));
    });
  });

  group('book page', () {
    test('other sources of the work are paired by volume', () async {
      addBook('bilinovel', 101, '书', workKey: '书');
      addBook('wenku8', 201, '书', workKey: '书');
      writeInfo(101, _info(101, '书', ['第1卷', '第2卷']));
      writeInfo(201, _info(201, '书', ['第一卷', '第二卷', '第三卷']));
      addDownload(images: 2, editions: 'tw');
      db.execute(
        "INSERT INTO follows (source, book_id, book_title, auto_download, "
        "traditional) VALUES ('wenku8', 201, '书', 1, 0)",
      );

      final b = await json('GET', '/api/books/bilinovel/101');
      expect(b['source'], 'bilinovel');
      expect(b['title'], '書');
      expect(b['rawTitle'], '书');
      expect(b['status'], '连载');
      expect(b['tags'], ['奇幻']);
      expect(b['cover'], '/api/covers/bilinovel/101');
      expect(b['follow'], isNull);
      expect(b['follows'], {
        'wenku8': {'id': 201, 'autoDownload': true, 'traditional': false},
      });
      final sources = (b['sources'] as List).cast<Map>();
      expect([for (final s in sources) s['source']], ['bilinovel', 'wenku8']);
      expect(sources[1]['match'], 'workKey');
      expect(sources[1]['url'], 'https://www.wenku8.net/book/201.htm');
      expect(sources[0]['blocked'], false);

      final rows = (b['rows'] as List).cast<Map>();
      expect(rows, hasLength(3));
      final cell = (rows.first['cells'] as Map)['bilinovel'] as Map;
      expect(cell['name'], '第1卷');
      expect(cell['downloaded'], {'original': false, 'tw': true});
      expect(cell['blocked'], false);
      expect(cell['quality'], containsPair('images', 2));
      expect((rows.first['cells'] as Map).keys, {'bilinovel', 'wenku8'});
      // The third wenku8 volume has no bilinovel counterpart.
      expect((rows[2]['cells'] as Map).keys, {'wenku8'});
    });

    test('the legacy id route serves bilinovel', () async {
      writeInfo(101, _info(101, '书', ['第1卷']));
      expect((await json('GET', '/api/books/101'))['source'], 'bilinovel');
    });

    test('an unsupported source is 404 and a failing engine 502', () async {
      expect(
        (await json('GET', '/api/books/nope/1', status: 404))['error'],
        contains('nope'),
      );
      final e = await json('GET', '/api/books/bilinovel/999', status: 502);
      expect(e['error'], contains('找不到书'));
    });

    test('one failing other source only hides itself', () async {
      addBook('bilinovel', 101, '书', workKey: '书');
      addBook('wenku8', 201, '书', workKey: '书');
      writeInfo(101, _info(101, '书', ['第1卷']));
      final b = await json('GET', '/api/books/bilinovel/101');
      final other = (b['sources'] as List).cast<Map>()[1];
      expect(other['source'], 'wenku8');
      expect(other['id'], 201);
      expect(other['title'], isNull);
      expect(other['error'], contains('找不到书'));
      expect((b['rows'] as List), hasLength(1));
    });

    test('a withdrawn book has every volume blocked', () async {
      writeInfo(101, _info(101, '书', ['第1卷'], blocked: true));
      final b = await json('GET', '/api/books/bilinovel/101');
      final cell = ((b['rows'] as List).first['cells'] as Map)['bilinovel'];
      expect((cell as Map)['blocked'], true);
      expect(((b['sources'] as List).first as Map)['blocked'], true);
    });

    test('the index status wins over the page status', () async {
      addBook('bilinovel', 101, '书');
      db.execute("UPDATE books SET status = '完结' WHERE id = 101");
      writeInfo(101, _info(101, '书', ['第1卷'], status: '已动画化'));
      final b = await json('GET', '/api/books/bilinovel/101');
      expect(b['status'], '完结');
      expect(b['badges'], ['已动画化']);
    });
  });

  group('links', () {
    test('book link needs another source and stores both ways', () async {
      await json(
        'POST',
        '/api/books/bilinovel/101/link',
        body: {'otherSource': 'bilinovel', 'otherId': 5},
        status: 400,
      );
      await json(
        'POST',
        '/api/books/bilinovel/101/link',
        body: {},
        status: 400,
      );
      await json(
        'POST',
        '/api/books/bilinovel/101/link',
        body: {'url': 'https://www.wenku8.net/book/201.htm'},
      );
      expect(
        db.select('SELECT * FROM work_links').single,
        containsPair('other_id', 201),
      );
      await json(
        'POST',
        '/api/books/bilinovel/101/link',
        body: {'otherSource': 'wenku8', 'otherId': '201', 'linked': false},
      );
      expect(db.select('SELECT linked FROM work_links').single['linked'], 0);
    });

    test('volume links pair, split and clear', () async {
      addBook('bilinovel', 101, '书', workKey: '书');
      addBook('wenku8', 201, '书', workKey: '书');
      Map<String, Object?> ref(String s, String n) => {'source': s, 'name': n};

      // Same source twice, an unknown source and a missing name are refused.
      for (final body in [
        {'a': ref('bilinovel', 'x'), 'b': ref('bilinovel', 'y')},
        {'a': ref('bilinovel', 'x'), 'b': ref('nope', 'y')},
        {'a': ref('bilinovel', ''), 'b': ref('wenku8', 'y')},
        {'a': 'x'},
      ]) {
        await json(
          'POST',
          '/api/books/bilinovel/101/volume-link',
          body: body,
          status: 400,
        );
      }
      await json(
        'POST',
        '/api/books/bilinovel/101/volume-link',
        body: {'a': ref('bilinovel', '第1卷'), 'b': ref('wenku8', '番外')},
      );
      expect(db.select('SELECT linked FROM volume_links').single['linked'], 1);
      await json(
        'POST',
        '/api/books/bilinovel/101/volume-link',
        body: {
          'a': ref('bilinovel', '第1卷'),
          'b': ref('wenku8', '番外'),
          'linked': false,
        },
      );
      expect(db.select('SELECT linked FROM volume_links').single['linked'], 0);
      expect(
        await json(
          'POST',
          '/api/books/bilinovel/101/volume-link',
          body: {'clear': true},
        ),
        {'cleared': 1},
      );
      expect(db.select('SELECT * FROM volume_links'), isEmpty);
    });
  });

  group('probe', () {
    test('an unsupported source is 404 and a failing engine 502', () async {
      await json('POST', '/api/books/nope/1/probe', status: 404);
      await json('GET', '/api/books/bilinovel/999/probe', status: 502);
    });

    test('start probes the volumes and reports cells', () async {
      writeInfo(101, _info(101, '书', ['第1卷', '第2卷']));
      final started = await json('POST', '/api/books/bilinovel/101/probe');
      expect(started.keys, containsAll(['running', 'done', 'total', 'cells']));
      expect(started['recommended'], contains('n1'));
      for (var i = 0; i < 100; i++) {
        if (!probes.status('bilinovel:101').running) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final done = await json('GET', '/api/books/bilinovel/101/probe');
      expect(done['running'], false);
      final cells = (done['cells'] as Map)['bilinovel'] as Map;
      expect(cells.keys, {'第1卷', '第2卷'});
      expect((cells['第1卷'] as Map)['illustrations'], 2);
    });
  });

  group('covers', () {
    const wenkuCover = 'http://img.wenku8.com/image/0/201/201s.jpg';

    test('a cached cover is served with its sniffed type', () async {
      final f = File(p.join(tmp.path, 'cache', 'covers', 'bilinovel-5.img'))
        ..parent.createSync(recursive: true);
      f.writeAsBytesSync([0x47, 0x49, 0x46, 0x38, 1]);
      final res = await call('GET', '/api/covers/5');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'image/gif');
      expect(res.headers['cache-control'], contains('max-age'));
      expect(coverRequests, isEmpty);
    });

    test('a missing cover is fetched once from the catalog URL', () async {
      addBook('wenku8', 201, '书', coverUrl: wenkuCover);
      final res = await call('GET', '/api/covers/wenku8/201');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'image/png');
      expect(coverRequests.single.toString(), wenkuCover);
      expect((await call('GET', '/api/covers/wenku8/201')).statusCode, 200);
      expect(coverRequests, hasLength(1));
    });

    test('a cover is only fetched from its own source\'s site', () async {
      // The address comes from site data; a tampered page must not make the
      // server request other hosts, least of all ones on its own network.
      for (final (id, url) in [
        (301, 'http://192.168.1.1/admin'),
        (302, 'http://127.0.0.1:8445/api/export'),
        (303, 'https://img.example/303.jpg'),
        (304, 'https://wenku8.com.evil.example/304.jpg'),
        (305, 'file:///etc/passwd'),
        (306, 'ftp://img.wenku8.com/306.jpg'),
        // Another source's site is not this source's.
        (307, 'https://www.bilinovel.com/files/article/image/307.jpg'),
        (308, '/relative/308.jpg'),
      ]) {
        addBook('wenku8', id, '书', coverUrl: url);
        expect(
          (await call('GET', '/api/covers/wenku8/$id')).statusCode,
          404,
          reason: url,
        );
      }
      expect(coverRequests, isEmpty);

      // Every name the site goes by, and their subdomains, are its own.
      for (final (id, url) in [
        (401, 'http://img.wenku8.com/image/0/401/401s.jpg'),
        (402, 'https://www.wenku8.net/402.jpg'),
        (403, 'https://IMG.WENKU8.CC/403.jpg'),
      ]) {
        addBook('wenku8', id, '书', coverUrl: url);
        expect(
          (await call('GET', '/api/covers/wenku8/$id')).statusCode,
          200,
          reason: url,
        );
      }
      addBook(
        'bilinovel',
        501,
        '书',
        coverUrl:
            'https://www.bilinovel.com/files/article/image/0/501/501s.jpg',
      );
      expect((await call('GET', '/api/covers/bilinovel/501')).statusCode, 200);
      expect(coverRequests, hasLength(4));
    });

    test('a redirect is followed only within the site', () async {
      const moved = 'https://img.wenku8.net/image/0/201/201s.jpg';
      addBook('wenku8', 201, '书', coverUrl: wenkuCover);
      coverRedirects[wenkuCover] = moved;
      expect((await call('GET', '/api/covers/wenku8/201')).statusCode, 200);
      expect(coverRequests.map((u) => '$u'), [wenkuCover, moved]);

      // Off the site: the target is never requested.
      const other = 'http://img.wenku8.com/image/0/202/202s.jpg';
      addBook('wenku8', 202, '书', coverUrl: other);
      coverRedirects[other] = 'http://169.254.169.254/latest/meta-data/';
      coverRequests.clear();
      expect((await call('GET', '/api/covers/wenku8/202')).statusCode, 404);
      expect(coverRequests.map((u) => '$u'), [other]);

      // A relative target stays on the site; a loop ends.
      const loop = 'http://img.wenku8.com/image/0/203/203s.jpg';
      addBook('wenku8', 203, '书', coverUrl: loop);
      coverRedirects[loop] = '/image/0/203/203s.jpg';
      coverRequests.clear();
      expect((await call('GET', '/api/covers/wenku8/203')).statusCode, 404);
      expect(coverRequests, hasLength(4));
    });

    test(
      'the engine\'s cover address is used when the catalog has none',
      () async {
        writeInfo(101, _info(101, '书', ['第1卷']));
        await json('GET', '/api/books/bilinovel/101');
        expect(
          (await call('GET', '/api/covers/bilinovel/101')).statusCode,
          200,
        );
        expect(
          coverRequests.single.toString(),
          'https://www.bilinovel.com/files/article/image/101.jpg',
        );
      },
    );

    test('a page that is not an image is never cached', () async {
      addBook('wenku8', 201, '书', coverUrl: wenkuCover);
      final cached = File(
        p.join(tmp.path, 'cache', 'covers', 'wenku8-201.img'),
      );
      coverBody = utf8.encode('<html>please verify you are human</html>');
      coverHeaders = {'content-type': 'text/html'};
      expect((await call('GET', '/api/covers/wenku8/201')).statusCode, 404);
      expect(cached.existsSync(), isFalse);

      // A type the sniffer does not know is trusted by its Content-Type.
      coverBody = [0, 0, 0, 0x1C, 0x66, 0x74, 0x79, 0x70];
      coverHeaders = {'content-type': 'image/avif'};
      expect((await call('GET', '/api/covers/wenku8/201')).statusCode, 200);
      expect(cached.existsSync(), isTrue);
    });

    test('unknown books and failed downloads are 404', () async {
      expect((await call('GET', '/api/covers/wenku8/1')).statusCode, 404);
      addBook('wenku8', 201, '书', coverUrl: wenkuCover);
      coverStatus = 403;
      expect((await call('GET', '/api/covers/wenku8/201')).statusCode, 404);
      expect(
        File(
          p.join(tmp.path, 'cache', 'covers', 'wenku8-201.img'),
        ).existsSync(),
        isFalse,
      );
    });
  });

  group('jobs', () {
    test('creating a job validates the request', () async {
      for (final body in [
        {
          'source': 'nope',
          'bookId': 1,
          'volumes': ['a'],
        },
        {'bookId': 1},
        {'bookId': 1, 'volumes': []},
        {
          'bookId': 1,
          'volumes': [1, 2],
        },
        {
          'volumes': ['a'],
        },
      ]) {
        final e = await json('POST', '/api/jobs', body: body, status: 400);
        expect(e['error'], isA<String>());
      }
      expect(db.select('SELECT * FROM jobs'), isEmpty);
    });

    test('a withdrawn book is refused and queues nothing', () async {
      writeInfo(102, _info(102, '书', ['第1卷'], blocked: true));
      final e = await json(
        'POST',
        '/api/jobs',
        body: {
          'bookId': 102,
          'volumes': ['第1卷'],
        },
        status: 400,
      );
      expect(e['error'], contains('已下架'));
      expect(e['error'], contains('嗶哩輕小說'));
      expect(db.select('SELECT * FROM jobs'), isEmpty);
    });

    test(
      'a job takes its title from the engine and merges when asked',
      () async {
        writeInfo(101, _info(101, '书', ['第1卷', '第2卷']));
        final j = await json(
          'POST',
          '/api/jobs',
          body: {
            'bookId': 101,
            'volumes': ['第1卷', '第2卷'],
            'merge': true,
          },
        );
        expect(j['source'], 'bilinovel');
        expect(j['bookTitle'], '書');
        expect(j['volumes'], ['第1卷', '第2卷']);
        expect(j['merge'], true);
        expect(j['traditional'], true);
        expect(j['origin'], 'manual');
        await idle();
      },
    );

    test('merge needs several volumes and a title may be given', () async {
      final j = await json(
        'POST',
        '/api/jobs',
        body: {
          'source': 'wenku8',
          'bookId': '55',
          'volumes': ['第1卷'],
          'merge': true,
          'traditional': false,
          'bookTitle': '自定',
        },
      );
      // The engine does not know book 55; the job is still queued.
      expect(j['bookId'], 55);
      expect(j['bookTitle'], '自定');
      expect(j['merge'], false);
      expect(j['traditional'], false);
      expect(j['sourceLabel'], '輕小說文庫');
      await idle();
    });

    test('an unreachable site falls back to a placeholder title', () async {
      final j = await json(
        'POST',
        '/api/jobs',
        body: {
          'bookId': 77,
          'volumes': ['第1卷'],
        },
      );
      expect(j['bookTitle'], '書號 77');
      await idle();
    });

    test('list puts running and queued first, finished newest first', () async {
      final done1 = addJob('done');
      final done2 = addJob('failed');
      final running = addJob('running', volumes: ['书']);
      final jobs = (await json('GET', '/api/jobs'))['jobs'] as List;
      expect([for (final j in jobs) (j as Map)['id']], [running, done2, done1]);
      expect((jobs.first as Map)['volumes'], ['書']);
      expect((jobs.first as Map)['status'], 'running');
      expect((jobs.first as Map)['downloadIds'], isEmpty);
    });

    test('finished jobs link to their files once', () async {
      final id = addJob('done');
      final d = addDownload();
      db.execute('UPDATE downloads SET job_id = ?', [id]);
      final jobs = (await json('GET', '/api/jobs'))['jobs'] as List;
      expect((jobs.single as Map)['downloadIds'], [d]);
    });

    test('clear needs statuses and removes finished jobs', () async {
      addJob('done');
      addJob('failed');
      final queued = addJob('queued');
      await json('POST', '/api/jobs/clear', body: {}, status: 400);
      await json(
        'POST',
        '/api/jobs/clear',
        body: {'statuses': []},
        status: 400,
      );
      expect(
        await json(
          'POST',
          '/api/jobs/clear',
          body: {
            'statuses': ['done'],
          },
        ),
        {'deleted': 1},
      );
      expect(db.select('SELECT id FROM jobs ORDER BY id').length, 2);
      expect(
        db.select('SELECT id FROM jobs WHERE id = ?', [queued]),
        hasLength(1),
      );
    });

    test('reorder validates its ids', () async {
      addJob('running');
      final b = addJob('queued');
      final c = addJob('queued');
      await json('POST', '/api/jobs/reorder', body: {}, status: 400);
      await json(
        'POST',
        '/api/jobs/reorder',
        body: {
          'ids': ['x'],
        },
        status: 400,
      );
      await json(
        'POST',
        '/api/jobs/reorder',
        body: {
          'ids': [c, b],
        },
      );
      expect(
        [
          for (final r in db.select(
            "SELECT id FROM jobs WHERE status = 'queued' ORDER BY queue_pos, id",
          ))
            r['id'],
        ],
        [c, b],
      );
    });

    test(
      'cancel, delete and retry answer 409 when they do not apply',
      () async {
        final done = addJob('done');
        final running = addJob('running');
        await json('POST', '/api/jobs/$done/cancel', status: 409);
        await json('DELETE', '/api/jobs/$running', status: 409);
        await json('POST', '/api/jobs/$done/retry', status: 409);
        await json('POST', '/api/jobs/9999/retry', status: 409);
        await json('DELETE', '/api/jobs/$done');
        expect(db.select('SELECT id FROM jobs WHERE id = ?', [done]), isEmpty);
      },
    );

    test('retry enqueues the volumes that did not finish', () async {
      final failed = addJob('failed', volumes: ['第1卷', '第2卷']);
      db.execute(
        'INSERT INTO downloads (source, book_id, book_title, volume_name, '
        "volume_key, chapter_count, variant, file_path, job_id, created_at) "
        "VALUES ('bilinovel', 101, '书', '第1卷', 'k', 1, 'tw', 'a.epub', ?, 'x')",
        [failed],
      );
      final j = await json('POST', '/api/jobs/$failed/retry');
      expect(j['volumes'], ['第2卷']);
      expect(j['id'], isNot(failed));
      await idle();
    });

    test('pause and resume a queued job, then the whole queue', () async {
      final id = addJob('queued');
      final done = addJob('done');
      await json('POST', '/api/jobs/pause-all');
      await json('POST', '/api/jobs/$id/pause');
      await json('POST', '/api/jobs/$done/pause', status: 409);
      await json('POST', '/api/jobs/$done/resume', status: 409);
      var list = await json('GET', '/api/jobs');
      expect(list['queuePaused'], isTrue);
      expect((list['jobs'] as List).first['status'], 'paused');
      final status = await json('GET', '/api/status');
      expect((status['counts'] as Map)['activeJobs'], 1);
      await json('POST', '/api/jobs/$id/resume');
      await json('POST', '/api/jobs/$id/resume', status: 409);
      await json('POST', '/api/jobs/$id/pause');
      final r = await json('POST', '/api/jobs/resume-all');
      expect(r['resumed'], 1);
      list = await json('GET', '/api/jobs');
      expect(list['queuePaused'], isFalse);
      // The resumed job now runs and fails at once (no engine here).
      Object? jobStatus() => db.select('SELECT status FROM jobs WHERE id = ?', [
        id,
      ]).single['status'];
      for (
        var i = 0;
        i < 200 && (jobStatus() != 'failed' || runner.busy);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(jobStatus(), 'failed');
      expect(runner.busy, isFalse);
    });

    test('cancel-all counts the jobs it stopped', () async {
      addJob('queued');
      addJob('queued');
      final r = await json('POST', '/api/jobs/cancel-all');
      expect(r['cancelled'], 2);
    });

    test('the log is plain text and tolerates a missing file', () async {
      final id = addJob('done');
      var res = await call('GET', '/api/jobs/$id/log');
      expect(res.headers['content-type'], 'text/plain; charset=utf-8');
      expect(await res.readAsString(), '（沒有記錄）');
      File(runner.logPath(id))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('hello\n');
      res = await call('GET', '/api/jobs/$id/log');
      expect(await res.readAsString(), 'hello\n');
    });
  });

  group('export and import', () {
    Future<Uint8List> export() async {
      final res = await call('GET', '/api/export?files=1');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'application/zip');
      expect(
        res.headers['content-disposition'],
        contains(Uri.encodeComponent('lightnovel-epub-hub-書庫-')),
      );
      return Uint8List.fromList(await res.read().expand((c) => c).toList());
    }

    List<String> follows() => [
      for (final r in db.select('SELECT book_title FROM follows'))
        r['book_title'] as String,
    ];

    test('an export imports back after confirmation and undoes', () async {
      db.execute(
        "INSERT INTO follows (source, book_id, book_title) VALUES ('bilinovel', 1, '甲')",
      );
      final archive = await export();
      db.execute('DELETE FROM follows');

      final summary = await json('POST', '/api/import', body: archive);
      expect(summary['counts'], containsPair('follows', 1));
      expect(summary['current'], containsPair('follows', 0));
      expect((await json('GET', '/api/import'))['staged'], summary);
      expect(follows(), isEmpty);

      await json('POST', '/api/import/apply');
      expect(follows(), ['甲']);
      expect((await json('GET', '/api/import'))['undo'], isNotNull);

      await json('POST', '/api/import/undo');
      expect(follows(), isEmpty);
      expect((await json('GET', '/api/import'))['undo'], isNull);
    });

    test('a staged import can be dropped', () async {
      await json('POST', '/api/import', body: await export());
      final state = await json('DELETE', '/api/import');
      expect(state['staged'], isNull);
      await json('POST', '/api/import/apply', status: 409);
    });

    test('no job is added while an import runs', () async {
      final upload = StreamController<List<int>>();
      final staging = api.handler(
        Request(
          'POST',
          Uri.parse('http://localhost/api/import'),
          body: upload.stream,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final e = await json(
        'POST',
        '/api/jobs',
        body: {
          'bookId': 101,
          'volumes': ['第1卷'],
        },
        status: 409,
      );
      expect(e['error'], contains('匯入'));
      final done = addJob('failed');
      await json('POST', '/api/jobs/$done/retry', status: 409);
      expect(db.select('SELECT * FROM jobs'), hasLength(1));

      upload.add(utf8.encode('not a zip'));
      await upload.close();
      expect((await staging).statusCode, 400);
    });

    test('a job is refused when an import starts during its lookup', () async {
      writeInfo(101, _info(101, '书', ['第1卷']));
      final hold = File(p.join(engineDir.path, 'hold'))..createSync();
      final creating = call(
        'POST',
        '/api/jobs',
        body: {
          'bookId': 101,
          'volumes': ['第1卷'],
        },
      );
      final asked = File(p.join(engineDir.path, 'asked'));
      for (var i = 0; i < 500 && !asked.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(asked.existsSync(), isTrue);
      final upload = StreamController<List<int>>();
      final staging = api.handler(
        Request(
          'POST',
          Uri.parse('http://localhost/api/import'),
          body: upload.stream,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(api.transfer.working, isTrue);
      hold.deleteSync();

      final res = await creating;
      expect(res.statusCode, 409);
      expect(await res.readAsString(), contains('匯入'));
      expect(db.select('SELECT * FROM jobs'), isEmpty);

      upload.add(utf8.encode('not a zip'));
      await upload.close();
      expect((await staging).statusCode, 400);
    });

    test('no file is converted while an import runs', () async {
      final id = addDownload(
        path: '简体/书/书 第1卷.epub',
        variant: 'original',
        bytes: _epub(),
      );
      final upload = StreamController<List<int>>();
      final staging = api.handler(
        Request(
          'POST',
          Uri.parse('http://localhost/api/import'),
          body: upload.stream,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final e = await json(
        'POST',
        '/api/library/convert',
        body: {
          'ids': [id],
          'variant': 'tw',
        },
        status: 409,
      );
      expect(e['error'], contains('匯入'));
      expect(db.select('SELECT * FROM downloads'), hasLength(1));

      upload.add(utf8.encode('not a zip'));
      await upload.close();
      expect((await staging).statusCode, 400);
    });

    test('refusals are answered with the reason', () async {
      expect(
        (await json(
          'POST',
          '/api/import',
          body: 'not a zip',
          status: 400,
        ))['error'],
        isA<String>(),
      );
      await json('POST', '/api/import/apply', status: 409);
      await json('POST', '/api/import/undo', status: 409);
    });

    test('an upload over the configured size is a 413', () async {
      final archive = await export();
      Api limited(int bytes) => Api(
        db: db,
        dataDir: tmp.path,
        indexers: api.indexers,
        engines: api.engines,
        runner: runner,
        follows: api.follows,
        upstream: api.upstream,
        probes: api.probes,
        transfer: Transfer(
          db,
          dataDir: tmp.path,
          busy: () => runner.busy,
          afterImport: () async {},
          maxUploadBytes: bytes,
        ),
        health: api.health,
        display: api.display,
      );
      final upload = File(p.join(tmp.path, 'transfer', 'upload.zip'));

      // Refused by its stated length, before anything is read.
      api = limited(archive.length - 1);
      final stated = await json(
        'POST',
        '/api/import',
        body: archive,
        status: 413,
      );
      expect(stated['error'], contains('IMPORT_MAX_BYTES'));
      expect(upload.existsSync(), isFalse);

      // Without a stated length it is counted, and nothing is kept.
      final half = archive.length ~/ 2;
      final streamed = await api.handler(
        Request(
          'POST',
          Uri.parse('http://localhost/api/import'),
          body: Stream.fromIterable([
            archive.sublist(0, half),
            archive.sublist(half),
          ]),
        ),
      );
      expect(streamed.statusCode, 413);
      expect(upload.existsSync(), isFalse);
      expect((await json('GET', '/api/import'))['staged'], isNull);

      // An archive of exactly the limit is accepted.
      api = limited(archive.length);
      await json('POST', '/api/import', body: archive);
    });
  });

  group('library', () {
    test('lists one book per folder with every source and file', () async {
      addBook('bilinovel', 101, '书');
      final a = addDownload(
        images: 4,
        editions: 'tw',
        created: '2026-12-02T00:00:00Z',
      );
      addDownload(
        source: 'wenku8',
        bookId: 201,
        volume: '第2卷',
        path: '繁體/书/书 第2卷.epub',
        created: '2026-12-01T00:00:00Z',
      );
      addDownload(
        title: '简体书',
        path: '简体/简体书/简体书.epub',
        variant: 'original',
        volume: '第1卷',
      );
      final r = await json('GET', '/api/library');
      final books = (r['books'] as List).cast<Map>();
      expect(books, hasLength(2));
      final byKey = {for (final b in books) b['key']: b};
      final shared = byKey['繁體/书']!;
      expect(shared['bookTitle'], '书');
      expect(shared['script'], 'tw');
      expect(shared['refs'], ['bilinovel:101', 'wenku8:201']);
      expect(shared['author'], '某');
      expect(shared['cover'], '/api/covers/bilinovel/101');
      final files = (shared['files'] as List).cast<Map>();
      expect(files, hasLength(2));
      final first = files.firstWhere((f) => f['id'] == a);
      expect(first['url'], '/files/$a');
      expect(first['sourceLabel'], '嗶哩輕小說');
      expect(first['volumes'], ['第1卷']);
      expect(first['merged'], false);
      expect(first['size'], 10);
      expect(first['quality'], {
        'editions': ['tw'],
        'editionInferred': false,
        'sources': ['台版 轉自 某組'],
        'images': 4,
        'missingImages': 1,
      });
      // Not analysed yet.
      expect(files.firstWhere((f) => f['id'] != a)['quality'], isNull);
      expect(byKey['简体/简体书']!['script'], 'original');
    });

    test('a book gone from the index lists without an author', () async {
      addDownload(bookId: 5);
      final books = (await json('GET', '/api/library'))['books'] as List;
      expect((books.single as Map)['author'], isNull);
    });

    test('delete removes the file, its empty folder and the row', () async {
      final id = addDownload();
      final other = addDownload(volume: '第2卷', path: '繁體/书/书 第2卷.epub');
      await json('DELETE', '/api/library/9999', status: 404);
      await json('DELETE', '/api/library/$id');
      expect(
        File(p.join(runner.libraryDir, '繁體/书/书 第1卷.epub')).existsSync(),
        isFalse,
      );
      // The folder stays while another file is in it.
      expect(Directory(p.join(runner.libraryDir, '繁體/书')).existsSync(), isTrue);
      await json('DELETE', '/api/library/$other');
      expect(
        Directory(p.join(runner.libraryDir, '繁體/书')).existsSync(),
        isFalse,
      );
      expect(db.select('SELECT * FROM downloads'), isEmpty);
    });

    test('bulk delete counts the files it found', () async {
      final a = addDownload();
      final b = addDownload(volume: '第2卷', path: '繁體/书/书 第2卷.epub');
      await json('POST', '/api/library/delete', body: {}, status: 400);
      await json('POST', '/api/library/delete', body: {'ids': []}, status: 400);
      expect(
        await json(
          'POST',
          '/api/library/delete',
          body: {
            'ids': [a, '$b', 9999, 'x'],
          },
        ),
        {'deleted': 2},
      );
      expect(db.select('SELECT * FROM downloads'), isEmpty);
    });

    test('files are served as EPUB attachments', () async {
      final id = addDownload(bytes: [1, 2, 3]);
      final res = await call('GET', '/files/$id');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'application/epub+zip');
      expect(res.headers['content-length'], '3');
      expect(
        res.headers['content-disposition'],
        allOf(
          contains('attachment'),
          contains(Uri.encodeComponent('书 第1卷.epub')),
        ),
      );
      expect(await res.read().expand((c) => c).toList(), [1, 2, 3]);
    });

    test('the read-only port gets the files and nothing else', () async {
      final id = addDownload(bytes: [1, 2, 3]);
      Future<Response> get(String path) async => api.fileHandler(
        Request('GET', Uri.parse('http://192.168.1.5:8446$path')),
      );
      expect((await get('/files/$id')).statusCode, 200);
      for (final path in ['/api/status', '/api/library', '/api/export']) {
        expect((await get(path)).statusCode, 404, reason: path);
      }
    });

    test('a row pointing out of the library reaches no file', () async {
      final outside = File(p.join(tmp.path, 'outside.epub'))
        ..writeAsStringSync('not yours');
      final id = addDownload(path: '../outside.epub', withFile: false);
      await json('GET', '/files/$id', status: 404);
      await json('GET', '/api/library/zip?ids=$id', status: 404);
      final cover = await call('GET', '/files/$id/cover');
      expect(cover.statusCode, 302);
      await json('DELETE', '/api/library/$id');
      expect(outside.existsSync(), isTrue);
      expect(db.select('SELECT * FROM downloads'), isEmpty);
    });

    test('a missing row or file is 404', () async {
      await json('GET', '/files/9999', status: 404);
      final id = addDownload(withFile: false);
      await json('GET', '/files/$id', status: 404);
    });

    test('a file shows its own cover, else the work\'s', () async {
      final archive = Archive()
        ..addFile(
          ArchiveFile.bytes(
            'META-INF/container.xml',
            utf8.encode(
              '<container><rootfiles><rootfile full-path="content.opf"/>'
              '</rootfiles></container>',
            ),
          ),
        )
        ..addFile(
          ArchiveFile.bytes(
            'content.opf',
            utf8.encode(
              '<package><manifest><item id="c" href="c.png" '
              'properties="cover-image"/></manifest></package>',
            ),
          ),
        )
        ..addFile(ArchiveFile.bytes('c.png', [0x89, 0x50, 0x4e, 0x47, 1]));
      final own = addDownload(bytes: ZipEncoder().encode(archive));
      final res = await call('GET', '/files/$own/cover');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'image/png');
      expect(await res.read().expand((c) => c).toList(), [
        0x89,
        0x50,
        0x4e,
        0x47,
        1,
      ]);

      final none = addDownload(
        source: 'wenku8',
        bookId: 7,
        path: '繁體/书/书 第2卷.epub',
      );
      final moved = await call('GET', '/files/$none/cover');
      expect(moved.statusCode, 302);
      expect(moved.headers['location'], '/api/covers/wenku8/7');

      await json('GET', '/files/9999/cover', status: 404);
    });

    test('zip bundles the existing selected files', () async {
      final a = addDownload(bytes: [1]);
      final b = addDownload(
        volume: '第2卷',
        path: '繁體/书/书 第2卷.epub',
        bytes: [2, 2],
      );
      final gone = addDownload(
        volume: '第3卷',
        path: '繁體/书/书 第3卷.epub',
        withFile: false,
      );
      await json('GET', '/api/library/zip', status: 404);
      await json('GET', '/api/library/zip?ids=$gone,9999,x', status: 404);

      final res = await call('GET', '/api/library/zip?ids=$a,$b,$gone');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'application/zip');
      // Named after the book folder, not the script root above it.
      expect(
        res.headers['content-disposition'],
        endsWith("''${Uri.encodeComponent('书.zip')}"),
      );
      final bytes = await res.read().expand((c) => c).toList();
      expect(res.headers['content-length'], '${bytes.length}');
      final zip = ZipDecoder().decodeBytes(bytes);
      expect(
        {for (final f in zip) f.name: f.readBytes()!.toList()},
        {
          '繁體/书/书 第1卷.epub': [1],
          '繁體/书/书 第2卷.epub': [2, 2],
        },
      );
      // The temporary archive is removed once streamed.
      final zips = Directory(p.join(tmp.path, 'cache', 'zip'));
      for (var i = 0; i < 100 && zips.listSync().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(zips.listSync(), isEmpty);
    });

    test('a ZIP download that stops early still removes the file', () async {
      final a = addDownload(bytes: List.filled(200000, 1));
      final res = await call('GET', '/api/library/zip?ids=$a');
      expect(res.statusCode, 200);
      final dir = Directory(p.join(tmp.path, 'cache', 'zip'));
      expect(dir.listSync(), hasLength(1));
      final first = Completer<void>();
      late StreamSubscription<List<int>> sub;
      sub = res.read().listen((_) {
        if (!first.isCompleted) first.complete();
      });
      await first.future;
      await sub.cancel();
      expect(dir.listSync(), isEmpty);
    });

    test('zip of several books keeps each book in its folder', () async {
      final a = addDownload();
      final b = addDownload(title: '乙', path: '繁體/乙/乙 第1卷.epub');
      final res = await call('GET', '/api/library/zip?ids=$a,$b');
      expect(
        res.headers['content-disposition'],
        endsWith("''${Uri.encodeComponent('輕小說.zip')}"),
      );
      final zip = ZipDecoder().decodeBytes(
        await res.read().expand((c) => c).toList(),
      );
      expect([for (final f in zip) f.name]..sort(), [
        '繁體/乙/乙 第1卷.epub',
        '繁體/书/书 第1卷.epub',
      ]);
    });

    test('convert validates its input and creates the other script', () async {
      final id = addDownload(
        path: '简体/书/书 第1卷.epub',
        variant: 'original',
        bytes: _epub(),
      );
      await json('POST', '/api/library/convert', body: {}, status: 400);
      await json(
        'POST',
        '/api/library/convert',
        body: {
          'ids': [id],
          'variant': 'bogus',
        },
        status: 400,
      );
      await json(
        'POST',
        '/api/library/convert',
        body: {'ids': [], 'variant': 'tw'},
        status: 400,
      );
      final r = await json(
        'POST',
        '/api/library/convert',
        body: {
          'ids': [id],
          'variant': 'tw',
        },
      );
      expect(r['created'], 1);
      final variants = {
        for (final row in db.select('SELECT variant, file_path FROM downloads'))
          row['variant']: row['file_path'],
      };
      expect(variants.keys, {'original', 'tw'});
      expect(
        File(p.join(runner.libraryDir, variants['tw'] as String)).existsSync(),
        isTrue,
      );
      // Converting again finds nothing to do.
      expect(
        (await json(
          'POST',
          '/api/library/convert',
          body: {
            'ids': [id],
            'variant': 'original',
          },
        ))['created'],
        0,
      );
    });
  });

  group('follows', () {
    test('put creates, updates and lists a follow', () async {
      writeInfo(101, _info(101, '书', ['第1卷']));
      expect(
        await json(
          'PUT',
          '/api/follows/bilinovel/101',
          body: {'autoDownload': true},
        ),
        {'autoDownload': true, 'traditional': true},
      );
      var row = db.select('SELECT * FROM follows').single;
      expect(row['book_title'], '书');
      expect(row['auto_download'], 1);

      await json(
        'PUT',
        '/api/follows/bilinovel/101',
        body: {'bookTitle': '改名', 'traditional': false},
      );
      row = db.select('SELECT * FROM follows').single;
      expect(row['book_title'], '改名');
      expect(row['auto_download'], 0);
      expect(row['traditional'], 0);

      final list = await json('GET', '/api/follows');
      expect(list['checking'], false);
      final f = (list['follows'] as List).single as Map;
      expect(f['rawTitle'], '改名');
      expect(f['sourceLabel'], '嗶哩輕小說');
      expect(f['cover'], '/api/covers/bilinovel/101');
      expect(f['error'], isNull);
      expect(f['hasUpdate'], false);
    });

    test('put validates the source and survives a failing engine', () async {
      await json('PUT', '/api/follows/nope/1', status: 404);
      await json('PUT', '/api/follows/bilinovel/404');
      expect(
        db.select('SELECT book_title FROM follows').single['book_title'],
        '書號 404',
      );
    });

    test('delete and ack', () async {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, has_update, '
        "update_summary, new_volumes, changed_volumes) VALUES "
        "('bilinovel', 1, '书', 1, 'x', '[\"第3卷\"]', '[\"第1卷\"]')",
      );
      var f =
          ((await json('GET', '/api/follows'))['follows'] as List).single
              as Map;
      expect(f['newVolumes'], ['第3卷']);
      expect(f['changedVolumes'], ['第1卷']);
      await json('POST', '/api/follows/bilinovel/1/ack');
      f =
          ((await json('GET', '/api/follows'))['follows'] as List).single
              as Map;
      expect(f['hasUpdate'], false);
      expect(f['newVolumes'], isEmpty);
      await json('DELETE', '/api/follows/bilinovel/1');
      expect(db.select('SELECT * FROM follows'), isEmpty);
    });

    test('a failed check shows its error', () async {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, check_error) '
        "VALUES ('wenku8', 2, '书', '连接失败')",
      );
      final f =
          ((await json('GET', '/api/follows'))['follows'] as List).single
              as Map;
      expect(f['error'], '连接失败');
    });

    test('updates sort before quiet follows', () async {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, has_update) '
        "VALUES ('bilinovel', 1, 'a', 0), ('bilinovel', 2, 'b', 1)",
      );
      final ids = [
        for (final f in (await json('GET', '/api/follows'))['follows'] as List)
          (f as Map)['bookId'],
      ];
      expect(ids, [2, 1]);
    });

    test('check starts a pass in the background', () async {
      expect(await json('POST', '/api/follows/check'), {'ok': true});
    });
  });

  test('upstream state is part of the status', () async {
    db.execute(
      "INSERT INTO kv (key, value) VALUES ('upstream.fake.latest', 'v0.3.0')",
    );
    final s = await json('GET', '/api/status');
    final upstream = s['upstream'] as Map;
    // The fields the UI's notice reads, then every engine's.
    expect(upstream['current'], 'v0.2.52');
    expect(upstream['latest'], 'v0.3.0');
    expect(upstream['updateAvailable'], true);
    expect(upstream['engines'], {
      'fake': {
        'name': 'Fake engine',
        'repo': 'https://github.com/example/fake',
        'current': 'v0.2.52',
        'latest': 'v0.3.0',
        'updateAvailable': true,
        'checkedAt': null,
      },
    });
  });

  test('the service has a fixed library folder', () async {
    final s = await json('GET', '/api/status');
    expect(s['bundle'], false);
    expect(s.containsKey('library'), isFalse);
    expect(s.containsKey('readerPort'), isFalse);
    expect(s.containsKey('readerUrl'), isFalse);
    await json('GET', '/api/library/location', status: 404);
    await json(
      'POST',
      '/api/library/location',
      body: {'dir': p.join(tmp.path, 'x')},
      status: 404,
    );
  });

  group('Windows build', () {
    late LibraryLocation library;

    setUp(() {
      library = LibraryLocation(tmp.path, configurable: true);
      runner = JobRunner(
        db,
        dataDir: tmp.path,
        // Never started: without an engine directory a job fails before
        // it spawns a process.
        command: const JobCommand('no-job-process'),
        engineDir: (_) => null,
        library: library,
      );
      api = Api(
        db: db,
        dataDir: tmp.path,
        indexers: api.indexers,
        engines: api.engines,
        runner: runner,
        follows: api.follows,
        upstream: api.upstream,
        probes: api.probes,
        transfer: Transfer(
          db,
          dataDir: tmp.path,
          busy: () => runner.busy,
          afterImport: () async {},
          library: library,
        ),
        health: api.health,
        display: api.display,
        bundle: true,
      );
    });

    test('the app update API exists only in the app window', () async {
      await json('GET', '/api/app-update', status: 404);
      await json('POST', '/api/app-update/check', status: 404);
      expect(
        (await json('GET', '/api/status')).containsKey('appUpdate'),
        false,
      );

      final feed = Uri.parse('https://example.test/latest');
      api = Api(
        db: db,
        dataDir: tmp.path,
        indexers: api.indexers,
        engines: api.engines,
        runner: runner,
        follows: api.follows,
        upstream: api.upstream,
        probes: api.probes,
        transfer: api.transfer,
        health: api.health,
        display: api.display,
        bundle: true,
        appUpdate: AppUpdater(
          db,
          bundleRoot: tmp.path,
          dataDir: tmp.path,
          current: '0.1.0',
          runner: runner,
          busy: () => false,
          announce: (_) {},
          feed: feed,
          client: MockClient((_) async => http.Response('', 503)),
        ),
      );
      final s = await json('GET', '/api/status');
      expect((s['appUpdate'] as Map)['current'], '0.1.0');
      final err = await json('POST', '/api/app-update/check', status: 502);
      expect(err['error'], contains('HTTP 503'));
      await json('POST', '/api/app-update/download', status: 409);
      await json('POST', '/api/app-update/apply', status: 409);
      await json('POST', '/api/app-update/auto', body: {}, status: 400);
      final off = await json(
        'POST',
        '/api/app-update/auto',
        body: {'enabled': false},
      );
      expect(off['auto'], false);
      expect((await json('GET', '/api/app-update'))['auto'], false);
    });

    test('status reports the library folder', () async {
      final s = await json('GET', '/api/status');
      expect(s['bundle'], true);
      expect(s['library'], {
        'dir': p.join(tmp.path, 'library'),
        'defaultDir': p.join(tmp.path, 'library'),
        'available': true,
        'moving': null,
        'error': null,
      });
    });

    test('moves the library to a chosen folder', () async {
      final id = addDownload();
      final to = p.join(tmp.path, 'books');
      final started = await json(
        'POST',
        '/api/library/location',
        body: {'dir': to},
      );
      expect(started['moving'], isNotNull);
      Map<String, Object?> state = started;
      for (var i = 0; i < 200 && state['moving'] != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        state = await json('GET', '/api/library/location');
      }
      expect(state['dir'], to);
      expect(state['error'], isNull);
      final res = await call('GET', '/files/$id');
      expect(res.statusCode, 200);
      expect(await res.readAsString(), 'epub:繁體/书/书 第1卷.epub');
      final books = (await json('GET', '/api/library'))['books'] as List;
      expect(
        ((books.single as Map)['files'] as List).single['path'],
        '繁體/书/书 第1卷.epub',
      );
    });

    test('an export with files waits for a move to end', () async {
      addDownload();
      library.moveTo(p.join(tmp.path, 'books'), db: db, busy: () => false);
      final refused = await call('GET', '/api/export?files=1');
      expect(refused.statusCode, 409);
      expect(await refused.readAsString(), contains('搬移'));
      final data = await call('GET', '/api/export');
      expect(data.statusCode, 200);
      await data.read().drain<void>();
      while (library.moving) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });

    test('the library is not moved while files are converted', () async {
      final id = addDownload(
        path: '简体/书/书 第1卷.epub',
        variant: 'original',
        bytes: _epub(),
      );
      final converting = json(
        'POST',
        '/api/library/convert',
        body: {
          'ids': [id],
          'variant': 'tw',
        },
      );
      var finished = false;
      unawaited(converting.whenComplete(() => finished = true));
      while (!library.converting && !finished) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(library.converting, isTrue);
      final e = await json(
        'POST',
        '/api/library/location',
        body: {'dir': p.join(tmp.path, 'books')},
        status: 409,
      );
      expect(e['error'], contains('轉換'));
      expect((await converting)['created'], 1);
      expect(library.converting, isFalse);
    });

    test('refuses a relative folder', () async {
      final r = await json(
        'POST',
        '/api/library/location',
        body: {'dir': 'books'},
        status: 400,
      );
      expect(r['error'], contains('完整'));
    });

    test('keeps records while the library folder is away', () async {
      final id = addDownload();
      File(
        p.join(tmp.path, 'library.json'),
      ).writeAsStringSync(jsonEncode({'dir': p.join(tmp.path, 'unplugged')}));
      final away = LibraryLocation(tmp.path, configurable: true);
      runner = JobRunner(
        db,
        dataDir: tmp.path,
        // Never started: without an engine directory a job fails before
        // it spawns a process.
        command: const JobCommand('no-job-process'),
        engineDir: (_) => null,
        library: away,
      );
      api = Api(
        db: db,
        dataDir: tmp.path,
        indexers: api.indexers,
        engines: api.engines,
        runner: runner,
        follows: api.follows,
        upstream: api.upstream,
        probes: api.probes,
        transfer: api.transfer,
        health: api.health,
        display: api.display,
        bundle: true,
      );
      final s = await json('GET', '/api/status');
      expect((s['library'] as Map)['available'], false);
      await json('DELETE', '/api/library/$id', status: 409);
      await json('GET', '/api/export?files=1', status: 409);
      final data = await call('GET', '/api/export');
      expect(data.statusCode, 200);
      await data.read().drain<void>();
      expect(
        db.select('SELECT 1 FROM downloads WHERE id = ?', [id]),
        hasLength(1),
      );
    });
  });
}
