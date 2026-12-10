import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/library/quality_backfill.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('backfillQuality analyses unanalysed files that exist', () async {
    final db = openMemoryDatabase();
    final dir = Directory.systemTemp.createTempSync('backfill_test');
    addTearDown(() {
      db.close();
      dir.deleteSync(recursive: true);
    });
    void addRow(String path, {int? images}) => db.execute(
      'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
      'chapter_count, variant, file_path, created_at, images) '
      "VALUES (1, '书', ?, 'k', 1, 'tw', ?, ?, ?)",
      [path, path, nowIso(), images],
    );
    final epub = ZipEncoder().encodeBytes(
      Archive()..add(
        ArchiveFile.bytes(
          'OEBPS/c.xhtml',
          utf8.encode('<p>臺版 轉自 天使動漫</p><img src="images/1.jpg"/>'),
        ),
      ),
    );
    File(p.join(dir.path, 'a.epub')).writeAsBytesSync(epub);
    addRow('a.epub');
    addRow('gone.epub');
    addRow('done.epub', images: 7);

    expect(await backfillQuality(db, dir.path), 1);
    Map<String, Object?> row(String path) => db.select(
      'SELECT editions, sources, images FROM downloads WHERE file_path = ?',
      [path],
    ).first;
    expect(row('a.epub'), {'editions': 'tw', 'sources': '天使動漫', 'images': 1});
    expect(row('gone.epub')['images'], isNull);
    expect(row('done.epub')['images'], 7);
  });

  test('backfillQuality infers the edition of fan translations', () async {
    final db = openMemoryDatabase();
    final dir = Directory.systemTemp.createTempSync('backfill_test');
    addTearDown(() {
      db.close();
      dir.deleteSync(recursive: true);
    });
    // Book 2 is filed as a web novel.
    db.execute(
      'INSERT INTO books (source, id, title, title_norm, indexed_at, web) '
      "VALUES ('bilinovel', 2, '书', '书', 'x', 1)",
    );
    final epub = ZipEncoder().encodeBytes(
      Archive()..add(
        ArchiveFile.bytes(
          'OEBPS/c.xhtml',
          utf8.encode('<p>第一話</p><p>翻譯by某人</p><p>正文</p>'),
        ),
      ),
    );
    for (final id in [1, 2]) {
      File(p.join(dir.path, '$id.epub')).writeAsBytesSync(epub);
      db.execute(
        'INSERT INTO downloads (source, book_id, book_title, volume_name, '
        'volume_key, chapter_count, variant, file_path, created_at) '
        "VALUES ('bilinovel', ?, '书', 'v', 'k', 1, 'tw', ?, 'x')",
        [id, '$id.epub'],
      );
    }

    expect(await backfillQuality(db, dir.path), 2);
    expect(
      db.select(
        'SELECT book_id, editions, edition_inferred FROM downloads '
        'ORDER BY book_id',
      ),
      [
        {'book_id': 1, 'editions': 'fan', 'edition_inferred': 1},
        {'book_id': 2, 'editions': 'web', 'edition_inferred': 1},
      ],
    );
  });
}
