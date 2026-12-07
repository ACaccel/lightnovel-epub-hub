import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:lightnovel_epub_hub/library/placement.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Directory library;

  setUp(() {
    db = openMemoryDatabase();
    library = Directory.systemTemp.createTempSync('placement_test');
  });

  tearDown(() {
    db.close();
    library.deleteSync(recursive: true);
  });

  void store(
    String path, {
    String source = 'bilinovel',
    int bookId = 1,
    String variant = 'tw',
    String editions = 'tw',
    List<String> keys = const ['k1'],
  }) {
    for (final k in keys) {
      db.execute(
        'INSERT INTO downloads (source, book_id, book_title, volume_name, '
        'volume_key, chapter_count, variant, file_path, created_at, editions) '
        "VALUES (?, ?, '書', ?, ?, 1, ?, ?, ?, ?)",
        [source, bookId, k, k, variant, path, nowIso(), editions],
      );
    }
    File(p.join(library.path, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
  }

  String place({
    String source = 'bilinovel',
    int bookId = 1,
    String variant = 'tw',
    String editions = 'tw',
    Set<String> keys = const {'k1'},
    String label = '台版・嗶哩輕小說',
  }) => placeLibraryFile(
    db,
    libraryDir: library.path,
    desired: '書/書 第一卷.epub',
    identity: FileIdentity(
      source: source,
      bookId: bookId,
      variant: variant,
      editions: editions,
      merged: false,
      volumeKeys: keys,
    ),
    label: label,
  );

  test('uses the preferred name when nothing holds it', () {
    expect(place(), '書/書 第一卷.epub');
  });

  test('a re-download of the same file replaces it', () {
    store('書/書 第一卷.epub');
    expect(place(), '書/書 第一卷.epub');
  });

  test('another source keeps its own file', () {
    store('書/書 第一卷.epub');
    expect(
      place(source: 'wenku8', bookId: 9, editions: 'fan', label: '網譯・輕小說文庫'),
      '書/書 第一卷［網譯・輕小說文庫］.epub',
    );
  });

  test('another edition from the same source keeps its own file', () {
    store('書/書 第一卷.epub', editions: 'fan');
    expect(place(), '書/書 第一卷［台版・嗶哩輕小說］.epub');
  });

  test('a re-download finds its file under the labelled name', () {
    store('書/書 第一卷.epub');
    store('書/書 第一卷［網譯・輕小說文庫］.epub', source: 'wenku8', editions: 'fan');
    expect(
      place(source: 'wenku8', editions: 'fan', label: '網譯・輕小說文庫'),
      '書/書 第一卷［網譯・輕小說文庫］.epub',
    );
  });

  test('counts up when the labelled name is taken too', () {
    store('書/書 第一卷.epub');
    store('書/書 第一卷［台版・嗶哩輕小說］.epub', bookId: 2);
    expect(place(bookId: 3), '書/書 第一卷［台版・嗶哩輕小說］(2).epub');
  });

  test('a file on disk without a record is never overwritten', () {
    File(p.join(library.path, '書', '書 第一卷.epub'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
    expect(place(), '書/書 第一卷［台版・嗶哩輕小說］.epub');
  });

  test('placementLabel names editions and source', () {
    expect(placementLabel([Edition.taiwan], '輕小說文庫'), '台版・輕小說文庫');
    expect(
      placementLabel([Edition.fan, Edition.web], '嗶哩輕小說'),
      '網譯+web版・嗶哩輕小說',
    );
    expect(placementLabel([], '嗶哩輕小說'), '版本不明・嗶哩輕小說');
  });

  test('fileNameWithSuffix keeps the name within the byte limit', () {
    final long = '${'長' * 100}.epub';
    final name = fileNameWithSuffix(long, '［台版・輕小說文庫］');
    expect(utf8.encode(name).length, lessThanOrEqualTo(maxFileNameBytes));
    expect(name, endsWith('［台版・輕小說文庫］.epub'));
    expect(fileNameWithSuffix('短.epub', '［x］'), '短［x］.epub');
  });
}
