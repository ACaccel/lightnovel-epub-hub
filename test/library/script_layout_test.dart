import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/library/script_layout.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _toSimplified = {'書': '书', '冊': '册'};

Future<List<String>> _fake(List<String> inputs) async => [
  for (final s in inputs) s.split('').map((c) => _toSimplified[c] ?? c).join(),
];

void main() {
  late Database db;
  late Directory library;

  setUp(() {
    db = openMemoryDatabase();
    library = Directory.systemTemp.createTempSync('layout_test');
  });

  tearDown(() {
    db.close();
    library.deleteSync(recursive: true);
  });

  void store(
    String path,
    String variant, {
    List<String> volumes = const ['v'],
  }) {
    for (final v in volumes) {
      db.execute(
        'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
        'chapter_count, variant, file_path, created_at) '
        "VALUES (1, '書', ?, ?, 1, ?, ?, ?)",
        [v, v, variant, path, nowIso()],
      );
    }
    File(p.join(library.path, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(path);
  }

  List<String> paths() => [
    for (final r in db.select(
      'SELECT DISTINCT file_path FROM downloads ORDER BY file_path',
    ))
      r['file_path'] as String,
  ];

  test(
    'moves each script under its root and renames Simplified files',
    () async {
      store('書/書 上冊.epub', 'tw', volumes: ['v1', 'v2']);
      store('書/書 上册（簡）.epub', 'original');
      store('書/書 下冊.epub', 'original');

      expect(
        await migrateLibraryLayout(db, library.path, toSimplified: _fake),
        3,
      );
      expect(paths(), ['简体/书/书 上册.epub', '简体/书/书 下册.epub', '繁體/書/書 上冊.epub']);
      expect(
        File(p.join(library.path, '简体', '书', '书 上册.epub')).readAsStringSync(),
        '書/書 上册（簡）.epub',
      );
      expect(Directory(p.join(library.path, '書')).existsSync(), isFalse);
      expect(db.select('SELECT 1 FROM downloads').length, 4);
    },
  );

  test('does nothing once migrated', () async {
    store('書/書 上冊.epub', 'tw');
    await migrateLibraryLayout(db, library.path, toSimplified: _fake);
    expect(
      await migrateLibraryLayout(db, library.path, toSimplified: _fake),
      0,
    );
    expect(paths(), ['繁體/書/書 上冊.epub']);
  });

  test('never overwrites a file already at the target', () async {
    store('简体/书/书 上册.epub', 'original');
    store('書/書 上冊.epub', 'original');
    await migrateLibraryLayout(db, library.path, toSimplified: _fake);
    expect(paths(), ['简体/书/书 上册(2).epub', '简体/书/书 上册.epub']);
  });

  test('adopts a file moved just before an interrupted run ended', () async {
    store('書/書 上冊.epub', 'tw');
    // The rename happened, the database update did not.
    final moved = File(p.join(library.path, '繁體', '書', '書 上冊.epub'))
      ..parent.createSync(recursive: true);
    File(p.join(library.path, '書', '書 上冊.epub')).renameSync(moved.path);

    await migrateLibraryLayout(db, library.path, toSimplified: _fake);
    expect(paths(), ['繁體/書/書 上冊.epub']);
  });
}
