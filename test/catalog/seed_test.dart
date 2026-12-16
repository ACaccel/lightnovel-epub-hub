import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/catalog/probe_indexer.dart';
import 'package:lightnovel_epub_hub/catalog/seed.dart';
import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late File file;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('seed_test');
    file = File(p.join(tmp.path, 'catalog.json.gz'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void addBook(Database db, String source, int id, {String? missingAt}) {
    db.execute(
      'INSERT INTO books (source, id, title, title_norm, author, author_norm, '
      'intro, update_rank, blocked, work_key, web, missing_at, indexed_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        source,
        id,
        '書$id',
        '书$id',
        '作者',
        '作者',
        '簡介',
        id,
        id == 2 ? 1 : 0,
        '书$id',
        id == 3 ? 1 : 0,
        missingAt,
        '2026-01-01T00:00:00.000Z',
      ],
    );
  }

  /// A database holding three bilinovel books (one gone) and two of wenku8.
  Database source() {
    final db = openMemoryDatabase();
    addBook(db, 'bilinovel', 1);
    addBook(db, 'bilinovel', 2);
    addBook(db, 'bilinovel', 3, missingAt: '2026-01-02T00:00:00.000Z');
    addBook(db, 'wenku8', 1);
    addBook(db, 'wenku8', 3);
    db.execute("INSERT INTO kv VALUES ('catalog.keys_version', '2')");
    return db;
  }

  final exportedAt = DateTime.utc(2026, 12, 1);
  String? kv(Database db, String key) => db
      .select('SELECT value FROM kv WHERE key = ?', [key])
      .firstOrNull
      ?.columnAt(0);

  test('a new installation starts from the snapshot', () {
    final counts = exportCatalogSeed(source(), file, now: exportedAt);
    expect(counts, {'bilinovel': 2, 'wenku8': 2});
    expect(readCatalogSeedCounts(file), counts);

    final db = openMemoryDatabase();
    final added = importCatalogSeed(db, file, sources: ['bilinovel', 'wenku8']);
    expect(added, counts);
    final rows = db.select(
      "SELECT * FROM books WHERE source = 'wenku8' ORDER BY id",
    );
    expect([for (final r in rows) r['id']], [1, 3]);
    expect(rows.last['title'], '書3');
    expect(rows.last['work_key'], '书3');
    expect(rows.last['web'], 1);
    expect(rows.last['missing_at'], isNull);
    expect(rows.last['indexed_at'], exportedAt.toIso8601String());
    // The snapshot counts as a full pass made when it was exported, and its
    // keys keep the version of the rules that made them.
    for (final s in ['bilinovel', 'wenku8']) {
      expect(kv(db, 'catalog.$s.full.done_at'), exportedAt.toIso8601String());
    }
    expect(kv(db, 'catalog.keys_version'), '2');
  });

  test('a source that was indexed before is left alone', () {
    exportCatalogSeed(source(), file, now: exportedAt);
    final db = openMemoryDatabase();
    addBook(db, 'bilinovel', 9);
    db.execute("INSERT INTO kv VALUES ('catalog.wenku8.full.next_id', '51')");

    expect(
      importCatalogSeed(db, file, sources: ['bilinovel', 'wenku8']),
      isEmpty,
    );
    expect(db.select('SELECT id FROM books').single['id'], 9);
    expect(kv(db, 'catalog.keys_version'), isNull);
  });

  test('only the given sources are filled', () {
    exportCatalogSeed(source(), file, now: exportedAt);
    final db = openMemoryDatabase();
    expect(importCatalogSeed(db, file, sources: ['wenku8']), {'wenku8': 2});
    expect(
      db.select("SELECT 1 FROM books WHERE source = 'bilinovel'"),
      isEmpty,
    );
  });

  test('a missing snapshot adds nothing and an unknown one throws', () {
    final db = openMemoryDatabase();
    expect(importCatalogSeed(db, file, sources: ['wenku8']), isEmpty);

    file.writeAsBytesSync(gzip.encode(utf8.encode('{"format": 99}')));
    expect(
      () => importCatalogSeed(db, file, sources: ['wenku8']),
      throwsFormatException,
    );
    expect(db.select('SELECT 1 FROM books'), isEmpty);
  });

  test('keys of a snapshot without a version count as current', () {
    final from = source()..execute('DELETE FROM kv');
    exportCatalogSeed(from, file, now: exportedAt);
    final db = openMemoryDatabase();
    importCatalogSeed(db, file, sources: ['wenku8']);
    expect(kv(db, 'catalog.keys_version'), '$catalogKeysVersion');
  });

  test('a recent snapshot is updated, not rebuilt', () async {
    exportCatalogSeed(
      source(),
      file,
      now: DateTime.now().subtract(const Duration(days: 2)),
    );
    final db = openMemoryDatabase();
    importCatalogSeed(db, file, sources: ['wenku8']);
    final calls = <(int, int)>[];
    final indexer = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (from, to) async* {
        calls.add((from, to));
        for (var id = from; id <= to; id++) {
          yield ProbeEntry(id: id, missing: true);
        }
      },
      batchSize: 5,
      missStop: 5,
    );
    await indexer.ensureFresh();
    // Only ids past the highest known one are probed.
    expect(calls.first.$1, 4);
    expect(indexer.status.bookCount, 2);
    expect(indexer.status.lastUpdated, isNotNull);
  });
}
