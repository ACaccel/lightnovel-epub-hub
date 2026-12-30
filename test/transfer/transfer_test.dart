import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/transfer/transfer.dart';
import 'package:lightnovel_epub_hub/update/app_update.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/permissions.dart';

/// A data directory with its own database, as one installation has.
class _Site {
  final String dir;
  final Database db;
  bool busy = false;
  int imports = 0;
  bool failAfterImport = false;
  late final Transfer transfer = Transfer(
    db,
    dataDir: dir,
    busy: () => busy,
    afterImport: () async {
      // The job queue waits while an import runs; it must be free here.
      expect(transfer.working, isFalse);
      imports++;
      if (failAfterImport) throw StateError('OpenCC missing');
    },
  );

  _Site(this.dir, {int? schema})
    : db = _open(p.join(dir, 'app.db'), schema: schema);

  static Database _open(String path, {int? schema}) {
    Directory(p.dirname(path)).createSync(recursive: true);
    if (schema == null) return openAppDatabase(path);
    final db = sqlite3.open(path);
    migrate(db, target: schema);
    return db;
  }

  String get library => p.join(dir, 'library');

  void follow(int id, String title) => db.execute(
    'INSERT INTO follows (source, book_id, book_title) VALUES (?, ?, ?)',
    ['bilinovel', id, title],
  );

  int job(String title) {
    db.execute(
      'INSERT INTO jobs (book_id, book_title, volumes_json, created_at) '
      "VALUES (1, ?, '[]', ?)",
      [title, nowIso()],
    );
    return db.lastInsertRowId;
  }

  void file(String rel, String content) {
    final f = File(p.join(library, rel))..parent.createSync(recursive: true);
    f.writeAsStringSync(content);
    record(rel, content.length);
  }

  /// A downloads row only, as a crafted or damaged database may hold.
  void record(String rel, [int size = 0]) {
    db.execute(
      'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
      'chapter_count, variant, file_path, file_size, created_at) '
      "VALUES (1, 'b', 'v', 'k', 1, '', ?, ?, ?)",
      [rel, size, nowIso()],
    );
  }

  List<String> follows() => [
    for (final r in db.select(
      'SELECT book_title FROM follows ORDER BY book_title',
    ))
      r['book_title'] as String,
  ];

  String read(String rel) => File(p.join(library, rel)).readAsStringSync();
  bool has(String rel) => File(p.join(library, rel)).existsSync();
}

Stream<List<int>> _upload(File zip) => zip.openRead();

void main() {
  test('the size limit is worded in the unit that fits it', () {
    expect(uploadTooLargeMessage(3 << 30), contains('（3.0 GB）'));
    expect(uploadTooLargeMessage(500 << 20), contains('（500.0 MB）'));
    expect(uploadTooLargeMessage(1000), contains('（1000 bytes）'));
    expect(uploadTooLargeMessage(1000), contains('IMPORT_MAX_BYTES'));
  });

  late Directory tmp;
  late _Site source;
  late _Site target;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('transfer_test');
    source = _Site(p.join(tmp.path, 'source'));
    target = _Site(p.join(tmp.path, 'target'));
  });

  tearDown(() {
    source.db.close();
    target.db.close();
    tmp.deleteSync(recursive: true);
  });

  test('export and import move the data and merge the library', () async {
    source.follow(1, '甲');
    source.follow(2, '乙');
    for (var i = 0; i < 5; i++) {
      source.job('job $i');
    }
    source.file('繁體/甲/甲 第1卷.epub', 'from source');
    source.file('繁體/甲/甲 第2卷.epub', 'only in source');
    source.db.execute('INSERT INTO work_links VALUES (?, ?, ?, ?, ?)', [
      'bilinovel',
      1,
      'wenku8',
      9,
      1,
    ]);

    target.follow(3, '丙');
    target.file('繁體/甲/甲 第1卷.epub', 'kept from target');
    target.file('繁體/丙/丙 第1卷.epub', 'only in target');
    Directory(p.join(target.dir, 'jobs', '1')).createSync(recursive: true);

    final zip = await source.transfer.export(files: true);
    final summary = await target.transfer.stage(_upload(zip));
    expect(summary['counts'], {
      'follows': 2,
      'downloads': 2,
      'books': 0,
      'links': 1,
    });
    expect(summary['current'], containsPair('follows', 1));
    expect(summary['files'], {
      'count': 2,
      'bytes': 'from source'.length + 'only in source'.length,
      'existing': 1,
    });
    // Nothing changes before the user confirms.
    expect(target.follows(), ['丙']);
    expect((await target.transfer.state())['staged'], summary);

    final result = await target.transfer.apply();
    expect(result['filesAdded'], 1);
    expect(result['filesSkipped'], 1);
    expect(target.follows(), unorderedEquals(['甲', '乙']));
    expect(target.read('繁體/甲/甲 第1卷.epub'), 'kept from target');
    expect(target.read('繁體/甲/甲 第2卷.epub'), 'only in source');
    expect(target.has('繁體/丙/丙 第1卷.epub'), isTrue);
    // New jobs continue after the imported ids.
    expect(target.job('new'), 6);
    expect(Directory(p.join(target.dir, 'jobs')).listSync(), isEmpty);
    expect(target.imports, 1);
    final state = (await target.transfer.state());
    expect(state['staged'], isNull);
    expect(state['undo'], containsPair('addedFiles', 1));
  });

  test('undo restores the database and removes the added files', () async {
    source.follow(1, '甲');
    source.file('繁體/甲/甲 第1卷.epub', 'from source');
    target.follow(3, '丙');
    target.file('繁體/丙/丙 第1卷.epub', 'only in target');

    await target.transfer.stage(
      _upload(await source.transfer.export(files: true)),
    );
    await target.transfer.apply();
    expect(target.follows(), ['甲']);

    final result = await target.transfer.undo();
    expect(result['filesRemoved'], 1);
    expect(target.follows(), ['丙']);
    expect(target.has('繁體/甲/甲 第1卷.epub'), isFalse);
    expect(Directory(p.join(target.library, '繁體', '甲')).existsSync(), isFalse);
    expect(target.has('繁體/丙/丙 第1卷.epub'), isTrue);
    expect((await target.transfer.state())['undo'], isNull);
    expect(target.imports, 2);
    await expectLater(
      target.transfer.undo(),
      throwsA(
        isA<TransferException>().having((e) => e.conflict, 'conflict', true),
      ),
    );
  });

  test('exports only the files the database records', () async {
    source.file('繁體/甲/甲 第1卷.epub', 'ours');
    File(p.join(source.library, 'mine.epub')).writeAsStringSync('the user\'s');
    final zip = await source.transfer.export(files: true);
    final names = ZipDecoder()
        .decodeBytes(zip.readAsBytesSync())
        .files
        .map((f) => f.name)
        .where((n) => n.endsWith('.epub'))
        .toList();
    expect(names, ['library/繁體/甲/甲 第1卷.epub']);
    expect((await source.transfer.state())['library'], {
      'count': 1,
      'bytes': 4,
    });
  });

  test('an export without files leaves the library alone', () async {
    source.file('繁體/甲/甲 第1卷.epub', 'from source');
    final zip = await source.transfer.export(files: false);
    final names = [
      for (final f in ZipDecoder().decodeBytes(zip.readAsBytesSync())) f.name,
    ];
    expect(names, unorderedEquals(['manifest.json', 'app.db']));

    final summary = await target.transfer.stage(_upload(zip));
    expect(summary['files'], isNull);
    await target.transfer.apply();
    expect(target.has('繁體/甲/甲 第1卷.epub'), isFalse);
    expect(
      target.db.select('SELECT file_path FROM downloads').single['file_path'],
      '繁體/甲/甲 第1卷.epub',
    );
  });

  test('an archive from an older version is migrated on import', () async {
    final old = _Site(p.join(tmp.path, 'old'), schema: 8);
    addTearDown(old.db.close);
    old.follow(1, '甲');
    final summary = await target.transfer.stage(
      _upload(await old.transfer.export(files: false)),
    );
    expect(summary['schema'], 8);
    await target.transfer.apply();
    expect(target.follows(), ['甲']);
    expect(
      target.db.select('PRAGMA user_version').first.columnAt(0),
      schemaVersion,
    );
    // A table added after schema 8 exists and is empty.
    expect(target.db.select('SELECT * FROM volume_links'), isEmpty);
  });

  test('an archive from a newer version is refused', () async {
    source.db.execute('PRAGMA user_version = ${schemaVersion + 1}');
    final zip = await source.transfer.export(files: false);
    await expectLater(
      target.transfer.stage(_upload(zip)),
      throwsA(
        isA<TransferException>()
            .having((e) => e.message, 'message', contains('較新'))
            .having((e) => e.conflict, 'conflict', false),
      ),
    );
    expect((await target.transfer.state())['staged'], isNull);
    expect(Directory(p.join(target.dir, 'transfer')).listSync(), isEmpty);
  });

  group('refuses archives it did not write', () {
    Future<File> zipOf(Map<String, List<int>> entries) async {
      final path = p.join(tmp.path, 'crafted.zip');
      final archive = Archive();
      for (final MapEntry(:key, :value) in entries.entries) {
        archive.addFile(ArchiveFile.bytes(key, value));
      }
      File(path).writeAsBytesSync(ZipEncoder().encode(archive));
      return File(path);
    }

    Future<List<int>> dbBytes() async {
      final zip = await source.transfer.export(files: false);
      return ZipDecoder()
          .decodeBytes(zip.readAsBytesSync())
          .findFile('app.db')!
          .readBytes()!;
    }

    List<int> manifest([Map<String, Object?> extra = const {}]) => utf8.encode(
      jsonEncode({'format': 'lightnovel-epub-hub', 'version': 1, ...extra}),
    );

    for (final (name, entries)
        in <(String, Future<Map<String, List<int>>> Function())>[
          ('not a zip', () async => {}),
          ('no manifest', () async => {'app.db': await dbBytes()}),
          (
            'another format version',
            () async => {
              'manifest.json': manifest({'version': 2}),
              'app.db': await dbBytes(),
            },
          ),
          (
            'a database that is not SQLite',
            () async => {
              'manifest.json': manifest(),
              'app.db': utf8.encode('not a database at all, just text'),
            },
          ),
          (
            'a path out of the library',
            () async => {
              'manifest.json': manifest(),
              'app.db': await dbBytes(),
              'library/../escape.epub': [1],
            },
          ),
          (
            'a file that is not an EPUB',
            () async => {
              'manifest.json': manifest(),
              'app.db': await dbBytes(),
              'library/繁體/x/run.sh': [1],
            },
          ),
        ]) {
      test(name, () async {
        final File zip;
        if (name == 'not a zip') {
          zip = File(p.join(tmp.path, 'text.zip'))..writeAsStringSync('hello');
        } else {
          zip = await zipOf(await entries());
        }
        await expectLater(
          target.transfer.stage(_upload(zip)),
          throwsA(isA<TransferException>()),
        );
        expect((await target.transfer.state())['staged'], isNull);
        expect(File(p.join(tmp.path, 'escape.epub')).existsSync(), isFalse);
      });
    }
  });

  group('refuses a database that names files outside the library', () {
    for (final path in [
      '/etc/passwd',
      '../../outside.epub',
      '繁體/../../outside.epub',
      r'繁體\..\..\outside.epub',
      'C:/Windows/win.ini.epub',
      '繁體/甲/notes.txt',
      '',
    ]) {
      test(path.isEmpty ? '(empty)' : path, () async {
        source.follow(1, '甲');
        source.record(path);
        final zip = await source.transfer.export(files: true);
        await expectLater(
          target.transfer.stage(_upload(zip)),
          throwsA(
            isA<TransferException>()
                .having((e) => e.message, 'message', contains('不安全'))
                .having((e) => e.conflict, 'conflict', false),
          ),
        );
        expect((await target.transfer.state())['staged'], isNull);
      });
    }

    test('also when the staged database changes before apply', () async {
      source.follow(1, '甲');
      source.file('繁體/甲/甲 第1卷.epub', 'from source');
      target.follow(3, '丙');
      await target.transfer.stage(
        _upload(await source.transfer.export(files: true)),
      );
      final staged = sqlite3.open(p.join(target.dir, 'transfer', 'staged.db'));
      staged.execute(
        'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
        "chapter_count, variant, file_path, created_at) VALUES "
        "(1, 'b', 'v', 'k', 1, '', '/etc/passwd', 'x')",
      );
      staged.close();

      await expectLater(
        target.transfer.apply(),
        throwsA(isA<TransferException>()),
      );
      expect(target.follows(), ['丙']);
      expect(target.has('繁體/甲/甲 第1卷.epub'), isFalse);
      expect((await target.transfer.state())['undo'], isNull);
    });
  });

  test('undo migrates a database saved by an older version', () async {
    source.follow(1, '甲');
    target.follow(3, '丙');
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    await target.transfer.apply();

    // As if the import happened before an update that bumped the schema.
    final old = _Site(p.join(tmp.path, 'old'), schema: 8);
    addTearDown(old.db.close);
    old.follow(4, '丁');
    final backup = p.join(target.dir, 'transfer', 'before-import.db');
    File(backup).deleteSync();
    old.db.execute('VACUUM INTO ?', [backup]);

    await target.transfer.undo();
    expect(target.follows(), ['丁']);
    expect(
      target.db.select('PRAGMA user_version').first.columnAt(0),
      schemaVersion,
    );
    expect(File(backup).existsSync(), isFalse);
    expect(Directory(p.join(target.dir, 'transfer')).listSync(), isEmpty);
  });

  test('undo refuses a saved database from a newer version', () async {
    source.follow(1, '甲');
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    await target.transfer.apply();
    final backup = sqlite3.open(
      p.join(target.dir, 'transfer', 'before-import.db'),
    );
    backup.execute('PRAGMA user_version = ${schemaVersion + 1}');
    backup.close();

    await expectLater(
      target.transfer.undo(),
      throwsA(
        isA<TransferException>()
            .having((e) => e.message, 'message', contains('較新'))
            .having((e) => e.conflict, 'conflict', false),
      ),
    );
    expect(target.follows(), ['甲']);
    expect((await target.transfer.state())['undo'], isNotNull);
  });

  test('a failing step after the import still reports it applied', () async {
    source.follow(1, '甲');
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    target.failAfterImport = true;
    final result = await target.transfer.apply();
    expect(result['counts'], containsPair('follows', 1));
    expect(target.follows(), ['甲']);
    expect(target.imports, 1);
    expect(target.transfer.working, isFalse);
    target.failAfterImport = false;
    await target.transfer.undo();
    expect(target.follows(), isEmpty);
  });

  test('a running download holds the import back', () async {
    source.follow(1, '甲');
    target.follow(3, '丙');
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    target.busy = true;
    await expectLater(
      target.transfer.apply(),
      throwsA(
        isA<TransferException>().having((e) => e.conflict, 'conflict', true),
      ),
    );
    expect(target.follows(), ['丙']);
    expect((await target.transfer.state())['staged'], isNotNull);

    target.busy = false;
    await target.transfer.apply();
    expect(target.follows(), ['甲']);
  });

  test('an aborted upload leaves nothing behind', () async {
    Stream<List<int>> aborted() async* {
      yield [0x50, 0x4B];
      throw const SocketException('connection reset');
    }

    await expectLater(
      target.transfer.stage(aborted()),
      throwsA(isA<SocketException>()),
    );
    expect(Directory(p.join(target.dir, 'transfer')).listSync(), isEmpty);
    expect((await target.transfer.state())['staged'], isNull);
  });

  test('cancel drops the uploaded archive', () async {
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    target.transfer.cancel();
    expect((await target.transfer.state())['staged'], isNull);
    await expectLater(
      target.transfer.apply(),
      throwsA(isA<TransferException>()),
    );
  });

  test('state reports the current library', () async {
    target.file('繁體/丙/丙 第1卷.epub', '12345');
    expect((await target.transfer.state())['library'], {
      'count': 1,
      'bytes': 5,
    });
  });

  group('the update state belongs to the installation', () {
    const own = ['appUpdate.latest', 'appUpdate.checkedAt'];
    const absent = ['appUpdate.from', 'appUpdate.resume'];

    setUp(() {
      expect([...own, ...absent], unorderedEquals(AppUpdater.installationKeys));
      for (final key in AppUpdater.installationKeys) {
        kvSet(source.db, key, 'crafted $key');
      }
      kvSet(source.db, 'appUpdate.auto', 'false');
      kvSet(source.db, 'other', 'imported');
      for (final key in own) {
        kvSet(target.db, key, 'own $key');
      }
      kvSet(target.db, 'appUpdate.auto', 'true');
    });

    Future<void> importSource() async {
      await target.transfer.stage(
        _upload(await source.transfer.export(files: false)),
      );
      await target.transfer.apply();
    }

    test('an import keeps it and takes over everything else', () async {
      await importSource();
      for (final key in own) {
        expect(kvGet(target.db, key), 'own $key');
      }
      for (final key in absent) {
        expect(kvGet(target.db, key), isNull, reason: key);
      }
      expect(kvGet(target.db, 'appUpdate.auto'), 'false');
      expect(kvGet(target.db, 'other'), 'imported');
    });

    test('undo keeps what it is now, not what was saved', () async {
      await importSource();
      // Changed by this installation after the import.
      kvSet(target.db, 'appUpdate.latest', 'newer');
      kvDelete(target.db, 'appUpdate.checkedAt');
      kvSet(target.db, 'appUpdate.from', '0.1.0');

      await target.transfer.undo();
      expect(kvGet(target.db, 'appUpdate.latest'), 'newer');
      expect(kvGet(target.db, 'appUpdate.checkedAt'), isNull);
      expect(kvGet(target.db, 'appUpdate.from'), '0.1.0');
      expect(kvGet(target.db, 'appUpdate.resume'), isNull);
      expect(kvGet(target.db, 'appUpdate.auto'), 'true');
      expect(kvGet(target.db, 'other'), isNull);
    });
  });

  group('after a second import', () {
    const first = '繁體/甲/甲 第1卷.epub';
    const second = '繁體/乙/乙 第1卷.epub';

    Future<void> import(String rel) async {
      final from = _Site(p.join(tmp.path, 'from-${p.basename(rel)}'));
      addTearDown(from.db.close);
      // Each export also records what the earlier import brought, as a
      // database that went on from it would.
      if (rel == second) from.file(first, 'first');
      from.file(rel, rel);
      await target.transfer.stage(
        _upload(await from.transfer.export(files: true)),
      );
      await target.transfer.apply();
    }

    test('undo removes only the files that one added', () async {
      await import(first);
      await import(second);
      final result = await target.transfer.undo();
      expect(result['filesRemoved'], 1);
      expect(target.has(first), isTrue);
      expect(target.has(second), isFalse);
    });

    test('undo never goes by the list of the first, even if the second could '
        'not overwrite it', () async {
      await import(first);
      // Stands for a failure between saving the backup and writing the
      // new list: the old list cannot be written over.
      final list = p.join(target.dir, 'transfer', 'imported-files.json');
      expect(Process.runSync('chmod', ['444', list]).exitCode, 0);
      try {
        await import(second);
      } on FileSystemException {
        // Where the import fails on the list, undo must still be safe.
      }
      await target.transfer.undo();
      expect(target.has(first), isTrue);
    }, skip: Platform.isWindows ? 'uses chmod' : permissionTestSkip);
  });

  test('a conversion holds apply and undo back until it ends', () async {
    source.follow(1, '甲');
    target.follow(3, '丙');
    await target.transfer.stage(
      _upload(await source.transfer.export(files: false)),
    );
    final refused = throwsA(
      isA<TransferException>().having((e) => e.conflict, 'conflict', true),
    );

    Future<void> whileConverting(Future<void> Function() check) async {
      final done = Completer<void>();
      final conversion = target.transfer.library.whileConverting(
        () => done.future,
      );
      await check();
      done.complete();
      await conversion;
    }

    await whileConverting(() => expectLater(target.transfer.apply(), refused));
    expect(target.follows(), ['丙']);
    await target.transfer.apply();
    expect(target.follows(), ['甲']);

    await whileConverting(() => expectLater(target.transfer.undo(), refused));
    expect(target.follows(), ['甲']);
    await target.transfer.undo();
    expect(target.follows(), ['丙']);
  });
}
