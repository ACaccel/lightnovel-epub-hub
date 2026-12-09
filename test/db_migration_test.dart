import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('v4 moves existing rows to the bilinovel source', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 3);
    db.execute(
      "INSERT INTO books (id, title, title_norm, indexed_at) VALUES (7, '书', '书', 'x')",
    );
    db.execute(
      'INSERT INTO follows (book_id, book_title, auto_download) '
      "VALUES (7, '书', 1)",
    );
    db.execute(
      'INSERT INTO jobs (book_id, book_title, volumes_json, created_at) '
      "VALUES (7, '书', '[]', 'x')",
    );
    db.execute(
      'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
      "chapter_count, variant, file_path, created_at) VALUES "
      "(7, '书', 'v', 'k', 1, 'tw', 'a/b.epub', 'x')",
    );
    db.execute(
      "INSERT INTO kv (key, value) VALUES ('catalog.full.done_at', 't')",
    );

    migrate(db);

    expect(db.select('SELECT source, id, work_key FROM books').single, {
      'source': 'bilinovel',
      'id': 7,
      'work_key': '',
    });
    expect(
      db.select('SELECT source, book_id, auto_download FROM follows').single,
      {'source': 'bilinovel', 'book_id': 7, 'auto_download': 1},
    );
    expect(db.select('SELECT source FROM jobs').single['source'], 'bilinovel');
    expect(
      db.select('SELECT source FROM downloads').single['source'],
      'bilinovel',
    );
    expect(
      db.select('SELECT key FROM kv').single['key'],
      'catalog.bilinovel.full.done_at',
    );
    // The same id may now exist once per source.
    db.execute(
      "INSERT INTO books (source, id, title, title_norm, indexed_at) "
      "VALUES ('wenku8', 7, '书', '书', 'x')",
    );
    expect(db.select('PRAGMA user_version').single.columnAt(0), 11);
    expect(db.select('SELECT * FROM probes'), isEmpty);
  });

  test('v8 drops bilinovel probes measured on part of the page', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 7);
    for (final source in ['bilinovel', 'wenku8']) {
      db.execute(
        'INSERT INTO probes (source, book_id, volume_key, volume_name, '
        "probed_at) VALUES (?, 1, 'k', 'v', 'x')",
        [source],
      );
    }
    migrate(db);
    expect(db.select('SELECT source FROM probes').map((r) => r['source']), [
      'wenku8',
    ]);
  });

  group('openAppDatabase', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('db_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('creates the schema in WAL mode with foreign keys on', () {
      final db = openAppDatabase(p.join(dir.path, 'app.db'));
      addTearDown(db.close);
      expect(db.select('PRAGMA journal_mode').single.columnAt(0), 'wal');
      expect(db.select('PRAGMA foreign_keys').single.columnAt(0), 1);
      final tables = {
        for (final r in db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ))
          r['name'],
      };
      expect(
        tables,
        containsAll([
          'books',
          'jobs',
          'downloads',
          'follows',
          'kv',
          'probes',
          'work_links',
          'volume_links',
        ]),
      );
    });

    test('reopening keeps the data and does not migrate twice', () {
      final path = p.join(dir.path, 'app.db');
      final first = openAppDatabase(path);
      first.execute("INSERT INTO kv (key, value) VALUES ('a', 'b')");
      first.close();
      final second = openAppDatabase(path);
      addTearDown(second.close);
      expect(second.select('SELECT value FROM kv').single['value'], 'b');
      expect(second.select('PRAGMA user_version').single.columnAt(0), 11);
    });
  });

  test('migrate is a no-op at or above the target', () {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    migrate(db, target: 5);
    expect(db.select('PRAGMA user_version').single.columnAt(0), 11);
  });

  test('nowIso is a UTC timestamp', () {
    final t = DateTime.parse(nowIso());
    expect(t.isUtc, isTrue);
    expect(DateTime.now().toUtc().difference(t).inSeconds.abs(), lessThan(5));
  });
}
