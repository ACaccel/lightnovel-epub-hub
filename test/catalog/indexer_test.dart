import 'dart:io';

import 'package:lightnovel_epub_hub/catalog/indexer.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _total = 3;

/// Serves fixture pages with a shrunken page count and ids made unique per
/// page so the crawl produces distinct books.
Future<String> Function(int) _fake(List<int> calls, {int? failPage}) {
  final p1 = File(
    'test/fixtures/bilinovel_lastupdate_p1.html',
  ).readAsStringSync();
  final last = File(
    'test/fixtures/bilinovel_lastupdate_last.html',
  ).readAsStringSync();
  return (page) async {
    calls.add(page);
    if (page == failPage) throw Exception('boom');
    var s = page == _total ? last : p1;
    s = s.replaceAllMapped(
      RegExp(r'(lastupdate_0_0_0_0_0_0_0_)(\d+)(_0\.html)'),
      (m) =>
          '${m.group(1)}${int.parse(m.group(2)!).clamp(1, _total)}'
          '${m.group(3)}',
    );
    return s.replaceAllMapped(
      RegExp(r'/novel/(\d+)\.html'),
      (m) => '/novel/${int.parse(m.group(1)!) + page * 100000}.html',
    );
  };
}

CatalogIndexer _indexer(
  Database db,
  List<int> calls, {
  int? failPage,
  int maxPages = 10,
}) => CatalogIndexer(
  db,
  fetchPage: _fake(calls, failPage: failPage),
  pageDelay: Duration.zero,
  retryBaseDelay: Duration.zero,
  incrementalMaxPages: maxPages,
);

void main() {
  test('buildFull crawls all pages and records completion', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    final ix = _indexer(db, calls);
    await ix.buildFull();
    expect(calls, [1, 2, 3]);
    expect(ix.status.state, IndexState.idle);
    expect(ix.status.bookCount, 30 + 30 + 4);
    expect(ix.status.pagesTotal, _total);
    expect(ix.status.lastUpdated, isNotNull);
    expect(
      db.select(
        "SELECT * FROM kv WHERE key='catalog.bilinovel.full.next_page'",
      ),
      isEmpty,
    );
    expect(
      db.select("SELECT * FROM kv WHERE key='catalog.bilinovel.full.done_at'"),
      hasLength(1),
    );
    final rank = db
        .select('SELECT update_rank FROM books WHERE id = ?', [205600])
        .first
        .columnAt(0);
    expect(rank, 1000);
    expect(ix.status.toJson()['state'], 'idle');
  });

  test('buildFull resumes from persisted page', () async {
    final db = openMemoryDatabase();
    db.execute(
      "INSERT INTO kv VALUES ('catalog.bilinovel.full.next_page', '3')",
    );
    final calls = <int>[];
    final ix = _indexer(db, calls);
    await ix.buildFull();
    expect(calls, [3]);
    expect(ix.status.bookCount, 4);
  });

  test('the status tells a rate limit from any other failure', () async {
    final db = openMemoryDatabase();
    Object failure = const EngineException('HTTP 429', code: rateLimitedCode);
    final ix = CatalogIndexer(
      db,
      fetchPage: (_) async => throw failure,
      pageDelay: Duration.zero,
      retryBaseDelay: Duration.zero,
    );
    await ix.buildFull();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.rateLimited, isTrue);
    // The wording alone does not count, and the mark does not outlive the
    // run that set it.
    failure = Exception('HTTP 429');
    await ix.buildFull();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.rateLimited, isFalse);
  });

  test('failure persists progress and sets error without throwing', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    final ix = _indexer(db, calls, failPage: 2);
    await ix.buildFull();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.error, contains('boom'));
    expect(calls, [1, 2, 2, 2]);
    expect(
      db
          .select(
            "SELECT value FROM kv WHERE key='catalog.bilinovel.full.next_page'",
          )
          .first
          .columnAt(0),
      '2',
    );
  });

  test('updateIncremental stops after an unchanged page', () async {
    final db = openMemoryDatabase();
    await _indexer(db, <int>[]).buildFull();
    final calls = <int>[];
    final ix = _indexer(db, calls);
    await ix.updateIncremental();
    expect(calls, [1]);
    expect(
      db.select(
        "SELECT * FROM kv WHERE key='catalog.bilinovel.incremental.done_at'",
      ),
      hasLength(1),
    );

    // A changed book on page 1 pulls in page 2, which is unchanged.
    db.execute("UPDATE books SET title = 'old' WHERE id = 105600");
    calls.clear();
    await ix.updateIncremental();
    expect(calls, [1, 2]);
    expect(
      db.select('SELECT title FROM books WHERE id = 105600').first.columnAt(0),
      '在怪異管理局當文職人員活下去',
    );
  });

  test('updateIncremental resumes past pages read before a failure', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    // Empty index: every page is new, and page 3 fails.
    await _indexer(db, calls, failPage: 3).updateIncremental();
    expect(calls.where((p) => p < 3), [1, 2]);
    calls.clear();
    // Pages 1 and 2 are now unchanged, but the crawl must reach page 3.
    await _indexer(db, calls).updateIncremental();
    expect(calls, [1, 2, 3]);
    calls.clear();
    await _indexer(db, calls).updateIncremental();
    expect(calls, [1]);
  });

  test('ensureFresh reads the whole listing again after fullEvery', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    await _indexer(db, calls).buildFull();
    db.execute(
      "UPDATE kv SET value = '2026-01-01T00:00:00Z' "
      "WHERE key = 'catalog.bilinovel.full.done_at'",
    );
    calls.clear();
    await _indexer(db, calls).ensureFresh();
    expect(calls, [1, 2, 3]);
  });

  test('updateIncremental honours incrementalMaxPages', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    final ix = _indexer(db, calls, maxPages: 2);
    await ix.updateIncremental(); // empty db: every page changed
    expect(calls, [1, 2]);
  });

  test(
    'ensureFresh builds, then skips while fresh, then updates when stale',
    () async {
      final db = openMemoryDatabase();
      final calls = <int>[];
      final ix = _indexer(db, calls);
      await ix.ensureFresh();
      expect(calls, [1, 2, 3]);
      calls.clear();
      await ix.ensureFresh();
      expect(calls, isEmpty);
      final old = DateTime.now()
          .toUtc()
          .subtract(const Duration(hours: 25))
          .toIso8601String();
      db.execute("UPDATE kv SET value = ? WHERE key LIKE 'catalog.%done_at'", [
        old,
      ]);
      await ix.ensureFresh();
      expect(calls, [1]);
    },
  );

  test('concurrent crawls are guarded', () async {
    final db = openMemoryDatabase();
    final calls = <int>[];
    final ix = _indexer(db, calls);
    await Future.wait([ix.buildFull(), ix.buildFull(), ix.ensureFresh()]);
    expect(calls, [1, 2, 3]);
  });

  group('markWeb', () {
    // The web listing serves the fixture's first page under its own ids.
    Future<String> Function(int) webPages(List<int> calls, {int? failPage}) {
      final fake = _fake(<int>[], failPage: failPage);
      return (page) async {
        calls.add(page);
        return fake(page);
      };
    }

    CatalogIndexer withWeb(Database db, List<int> webCalls, {int? failPage}) =>
        CatalogIndexer(
          db,
          fetchPage: _fake(<int>[]),
          fetchWebPage: webPages(webCalls, failPage: failPage),
          pageDelay: Duration.zero,
          retryBaseDelay: Duration.zero,
        );

    int webCount(Database db) =>
        db.select('SELECT COUNT(*) FROM books WHERE web = 1').first.columnAt(0)
            as int;

    test('marks exactly the listed books and replaces old marks', () async {
      final db = openMemoryDatabase();
      final webCalls = <int>[];
      final ix = withWeb(db, webCalls);
      await ix.buildFull();
      // A book that left the web listing.
      db.execute(
        'INSERT INTO books (source, id, title, title_norm, author, '
        'author_norm, work_key, indexed_at, web) '
        "VALUES ('bilinovel', 1, 'x', 'x', '', '', 'x', 'x', 1)",
      );
      await ix.markWeb();
      expect(webCalls, [1, 2, 3]);
      expect(webCount(db), 64);
      expect(ix.status.state, IndexState.idle);
    });

    test('a failed walk keeps the previous marks', () async {
      final db = openMemoryDatabase();
      await withWeb(db, <int>[]).buildFull();
      db.execute('UPDATE books SET web = 1 WHERE id = 205600');
      final ix = withWeb(db, <int>[], failPage: 2);
      await ix.markWeb();
      expect(ix.status.state, IndexState.error);
      expect(webCount(db), 1);
    });

    test('ensureFresh marks once per staleAfter', () async {
      final db = openMemoryDatabase();
      final webCalls = <int>[];
      await withWeb(db, webCalls).ensureFresh();
      expect(webCalls, [1, 2, 3]);
      webCalls.clear();
      await withWeb(db, webCalls).ensureFresh();
      expect(webCalls, isEmpty);
    });
  });
}
