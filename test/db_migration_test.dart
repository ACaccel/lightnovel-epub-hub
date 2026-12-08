import 'package:lightnovel_epub_hub/db.dart';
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
}
