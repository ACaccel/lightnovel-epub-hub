import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/library/location.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Directory tmp;
  late String data;

  setUp(() {
    db = openMemoryDatabase();
    tmp = Directory.systemTemp.createTempSync('location_test');
    data = p.join(tmp.path, 'data');
    Directory(p.join(data, 'library')).createSync(recursive: true);
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  String native(String rel) => p.joinAll(p.posix.split(rel));

  /// A recorded library file under [root] holding [content].
  void record(String root, String rel, [String? content]) {
    db.execute(
      'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
      'chapter_count, variant, file_path, created_at) '
      "VALUES (1, '書', 'v', 'v', 1, 'tw', ?, ?)",
      [rel, nowIso()],
    );
    File(p.join(root, native(rel)))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content ?? rel);
  }

  Future<void> settle(LibraryLocation l) async {
    while (l.moving) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  LibraryLocation chosen() => LibraryLocation(data, configurable: true);

  test('the service keeps the library in the data folder', () {
    File(
      p.join(data, 'library.json'),
    ).writeAsStringSync(jsonEncode({'dir': tmp.path}));
    final l = LibraryLocation(data);
    expect(l.dir, p.join(data, 'library'));
    expect(
      () => l.moveTo(p.join(tmp.path, 'x'), db: db, busy: () => false),
      throwsA(isA<LibraryMoveException>()),
    );
  });

  test('a chosen folder is read back, a broken file is ignored', () {
    final books = p.join(tmp.path, 'books');
    File(
      p.join(data, 'library.json'),
    ).writeAsStringSync(jsonEncode({'dir': books}));
    expect(chosen().dir, books);
    File(p.join(data, 'library.json')).writeAsStringSync('{');
    expect(chosen().dir, p.join(data, 'library'));
  });

  test('a missing chosen folder makes the library unavailable', () {
    final away = p.join(tmp.path, 'unplugged');
    File(
      p.join(data, 'library.json'),
    ).writeAsStringSync(jsonEncode({'dir': away}));
    final l = chosen();
    expect(l.available, isFalse);
    expect(l.ready, isFalse);
    expect(l.toJson()['available'], isFalse);
    expect(
      () => l.moveTo(p.join(tmp.path, 'x'), db: db, busy: () => false),
      throwsA(isA<LibraryMoveException>()),
    );
  });

  test('moves recorded files only and remembers the folder', () async {
    final l = chosen();
    final from = l.dir;
    record(from, '繁體/甲/甲 第1卷.epub');
    record(from, '简体/乙/乙 第1卷.epub');
    File(p.join(from, 'mine.epub')).writeAsStringSync('not ours');
    final to = p.join(tmp.path, 'books');
    File(p.join(to, 'other', 'keep.epub'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('the user\'s');
    var ended = 0;
    l.onMoveEnded = () => ended++;

    l.moveTo(to, db: db, busy: () => false);
    expect(l.moving, isTrue);
    expect(l.ready, isFalse);
    await settle(l);

    expect(ended, 1);
    expect(l.dir, to);
    expect(l.toJson()['error'], isNull);
    expect(
      File(p.join(to, native('繁體/甲/甲 第1卷.epub'))).readAsStringSync(),
      '繁體/甲/甲 第1卷.epub',
    );
    expect(File(p.join(to, native('简体/乙/乙 第1卷.epub'))).existsSync(), isTrue);
    expect(File(p.join(to, 'other', 'keep.epub')).existsSync(), isTrue);
    // Unrecorded files stay; emptied folders go.
    expect(File(p.join(from, 'mine.epub')).existsSync(), isTrue);
    expect(Directory(p.join(from, '繁體')).existsSync(), isFalse);
    expect(chosen().dir, to);
  });

  test('never overwrites a different file at the new place', () {
    final l = chosen();
    record(l.dir, '繁體/甲/甲 第1卷.epub');
    final to = p.join(tmp.path, 'books');
    File(p.join(to, native('繁體/甲/甲 第1卷.epub')))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('something else');
    expect(
      () => l.moveTo(to, db: db, busy: () => false),
      throwsA(
        isA<LibraryMoveException>().having(
          (e) => e.message,
          'message',
          contains('同名'),
        ),
      ),
    );
    expect(l.moving, isFalse);
    expect(File(p.join(l.dir, native('繁體/甲/甲 第1卷.epub'))).existsSync(), isTrue);
  });

  test('reuses an identical copy left by an interrupted move', () async {
    final l = chosen();
    final from = l.dir;
    record(from, '繁體/甲/a.epub', 'same');
    final to = p.join(tmp.path, 'books');
    File(p.join(to, native('繁體/甲/a.epub')))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('same');
    l.moveTo(to, db: db, busy: () => false);
    await settle(l);
    expect(l.dir, to);
    expect(File(p.join(from, native('繁體/甲/a.epub'))).existsSync(), isFalse);
  });

  test('puts files back when a move fails midway', () async {
    final l = chosen();
    final from = l.dir;
    // 简体 sorts first and moves; 繁體 cannot, as a file takes its folder name.
    record(from, '简体/乙/b.epub');
    record(from, '繁體/甲/a.epub');
    final to = p.join(tmp.path, 'books');
    File(p.join(to, '繁體'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('in the way');

    l.moveTo(to, db: db, busy: () => false);
    await settle(l);

    expect(l.dir, from);
    expect(l.toJson()['error'], contains('搬移失敗'));
    expect(File(p.join(from, native('简体/乙/b.epub'))).existsSync(), isTrue);
    expect(File(p.join(from, native('繁體/甲/a.epub'))).existsSync(), isTrue);
    expect(Directory(p.join(to, '简体')).existsSync(), isFalse);
    // The folder in the way was there before; the target folder stays.
    expect(Directory(to).existsSync(), isTrue);
    expect(File(p.join(data, 'library.json')).existsSync(), isFalse);
  });

  test('a failed move removes the folder it created', () async {
    final l = chosen();
    record(l.dir, '繁體/甲/a.epub');
    // Neither movable nor readable: the first step fails.
    final dir = p.join(l.dir, '繁體', '甲');
    Process.runSync('chmod', ['000', p.join(dir, 'a.epub')]);
    Process.runSync('chmod', ['555', dir]);
    addTearDown(() => Process.runSync('chmod', ['-R', 'u+rwx', l.dir]));
    final to = p.join(tmp.path, 'new');
    l.moveTo(to, db: db, busy: () => false);
    await settle(l);
    expect(l.toJson()['error'], contains('搬移失敗'));
    expect(Directory(to).existsSync(), isFalse);
  }, testOn: '!windows');

  test('refuses while busy, nested, relative or unchanged', () {
    final l = chosen();
    void refused(String target, {bool busy = false}) => expect(
      () => l.moveTo(target, db: db, busy: () => busy),
      throwsA(isA<LibraryMoveException>()),
      reason: target,
    );
    refused(p.join(tmp.path, 'books'), busy: true);
    refused(p.join(l.dir, 'inner'));
    refused(data);
    refused('books');
    refused(l.dir);
    refused('');
  });
}
