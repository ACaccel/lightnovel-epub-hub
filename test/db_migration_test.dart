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
    expect(db.select('PRAGMA user_version').single.columnAt(0), schemaVersion);
    expect(db.select('SELECT * FROM probes'), isEmpty);
  });

  test('rows written at v1 survive every step with the new defaults', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 1);
    db.execute(
      "INSERT INTO books (id, title, title_norm, indexed_at) VALUES (7, '书', '书', 'x')",
    );
    db.execute(
      'INSERT INTO jobs (book_id, book_title, volumes_json, created_at) '
      "VALUES (7, '书', '[]', 'x')",
    );
    db.execute(
      'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
      "chapter_count, variant, file_path, job_id, created_at) VALUES "
      "(7, '书', 'v', 'k', 1, 'tw', 'a/b.epub', 1, 'x')",
    );
    db.execute("INSERT INTO follows (book_id, book_title) VALUES (7, '书')");

    migrate(db);

    expect(
      db
          .select(
            'SELECT source, queue_pos, progress_base, missing_images FROM jobs',
          )
          .single,
      {
        'source': 'bilinovel',
        'queue_pos': 1,
        'progress_base': 0,
        'missing_images': 0,
      },
    );
    expect(
      db
          .select('SELECT source, editions, images, job_id FROM downloads')
          .single,
      {'source': 'bilinovel', 'editions': '', 'images': null, 'job_id': 1},
    );
    expect(db.select('SELECT web, missing_at FROM books').single, {
      'web': 0,
      'missing_at': null,
    });
    expect(db.select('SELECT new_volumes, check_error FROM follows').single, {
      'new_volumes': '[]',
      'check_error': '',
    });
    final indexes = {
      for (final r in db.select(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND tbl_name = 'downloads'",
      ))
        r['name'],
    };
    expect(indexes, containsAll(['downloads_job', 'downloads_file']));
  });

  test('a failing step leaves the old version, and a rerun completes', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 9);
    // Step 12 creates an index of this name, so the migration fails there,
    // after steps 10 and 11 already ran.
    db.execute('CREATE INDEX downloads_job ON kv(value)');
    expect(() => migrate(db), throwsA(isA<SqliteException>()));
    expect(db.select('PRAGMA user_version').single.columnAt(0), 9);
    expect(db.autocommit, isTrue);
    expect(
      db.select('PRAGMA table_info(books)').map((c) => c['name']),
      isNot(contains('missing_at')),
    );

    db.execute('DROP INDEX downloads_job');
    migrate(db);
    expect(db.select('PRAGMA user_version').single.columnAt(0), schemaVersion);
    expect(
      db.select('PRAGMA table_info(books)').map((c) => c['name']),
      containsAll(['missing_at', 'web']),
    );
  });

  test('v8 drops bilinovel probes measured on part of the page', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 7);
    for (final source in ['bilinovel', 'wenku8']) {
      db.execute(
        'INSERT INTO probes (source, book_id, volume_key, volume_name, '
        "editions, probed_at) VALUES (?, 1, 'k', 'v', 'tw', 'x')",
        [source],
      );
    }
    migrate(db);
    expect(db.select('SELECT source FROM probes').map((r) => r['source']), [
      'wenku8',
    ]);
  });

  test('v13 marks files without an edition for analysis', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 12);
    for (final (path, editions) in [('a.epub', ''), ('b.epub', 'tw')]) {
      db.execute(
        'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
        'chapter_count, variant, file_path, created_at, editions, images) '
        "VALUES (1, '书', 'v', 'k', 1, 'tw', ?, 'x', ?, 3)",
        [path, editions],
      );
    }
    migrate(db);
    expect(
      db.select(
        'SELECT file_path, images, edition_inferred FROM downloads '
        'ORDER BY file_path',
      ),
      [
        {'file_path': 'a.epub', 'images': null, 'edition_inferred': 0},
        {'file_path': 'b.epub', 'images': 3, 'edition_inferred': 0},
      ],
    );
  });

  test('v14 drops probes without an edition to sample them again', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 13);
    for (final (key, editions, error) in [
      ('a', '', null),
      ('b', 'tw', null),
      ('c', '', 'timeout'),
    ]) {
      db.execute(
        'INSERT INTO probes (source, book_id, volume_key, volume_name, '
        "editions, error, probed_at) VALUES ('s', 1, ?, 'v', ?, ?, 'x')",
        [key, editions, error],
      );
    }
    migrate(db);
    expect(
      db.select(
        'SELECT volume_key, edition_inferred FROM probes ORDER BY volume_key',
      ),
      [
        {'volume_key': 'b', 'edition_inferred': 0},
        {'volume_key': 'c', 'edition_inferred': 0},
      ],
    );
  });

  test('v15 fills follow volume lists from the summary and drops old keys', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    migrate(db, target: 14);
    for (final (id, hasUpdate, summary, added) in [
      (1, 1, '未下載 2 卷：第1卷、第2卷；內容有更新 1 卷：第3卷', '[]'),
      (2, 1, '內容有更新：短篇集', '[]'),
      (3, 1, '未下載 1 卷：第9卷', '["第9卷"]'),
      (4, 0, '未下載 1 卷：第1卷', '[]'),
    ]) {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, has_update, '
        "update_summary, new_volumes) VALUES ('bilinovel', ?, '书', ?, ?, ?)",
        [id, hasUpdate, summary, added],
      );
    }
    for (final key in [
      'upstream.latest',
      'upstream.checked_at',
      'upstream.bilinovel.latest',
    ]) {
      db.execute("INSERT INTO kv (key, value) VALUES (?, 'x')", [key]);
    }
    migrate(db);
    expect(
      db.select(
        'SELECT book_id, new_volumes, changed_volumes FROM follows '
        'ORDER BY book_id',
      ),
      [
        {
          'book_id': 1,
          'new_volumes': '["第1卷","第2卷"]',
          'changed_volumes': '["第3卷"]',
        },
        {'book_id': 2, 'new_volumes': '[]', 'changed_volumes': '["短篇集"]'},
        // Rows that already have lists, or no update, stay as they are.
        {'book_id': 3, 'new_volumes': '["第9卷"]', 'changed_volumes': '[]'},
        {'book_id': 4, 'new_volumes': '[]', 'changed_volumes': '[]'},
      ],
    );
    expect(db.select('SELECT key FROM kv').map((r) => r['key']), [
      'upstream.bilinovel.latest',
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
      expect(
        second.select('PRAGMA user_version').single.columnAt(0),
        schemaVersion,
      );
    });
  });

  test('migrate is a no-op at or above the target', () {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    migrate(db, target: 5);
    expect(db.select('PRAGMA user_version').single.columnAt(0), schemaVersion);
  });

  test('nowIso is a UTC timestamp', () {
    final t = DateTime.parse(nowIso());
    expect(t.isUtc, isTrue);
    expect(DateTime.now().toUtc().difference(t).inSeconds.abs(), lessThan(5));
  });
}
