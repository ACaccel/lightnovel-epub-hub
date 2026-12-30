import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/library/location.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// How the chosen operation fails: it throws, or the program stops there.
enum _Fault { error, crash }

/// Fails operation number [at] (from 0) of a move. With [copying], a rename
/// from one library folder to the other fails, as across drives.
class _FaultOps extends LibraryFileOps {
  final bool copying;
  final int? at;
  final _Fault fault;

  /// Keeps the files as they are at the moment of a crash; whatever the move
  /// does afterwards is undone by restoring them.
  final void Function() snapshot;
  int count = 0;
  String? failed;

  _FaultOps({
    required this.copying,
    required this.snapshot,
    this.at,
    this.fault = _Fault.error,
  });

  void _step(String what, {void Function()? halfDone}) {
    if (count++ != at) return;
    failed = what;
    halfDone?.call();
    if (fault == _Fault.crash) snapshot();
    throw FileSystemException('injected', what);
  }

  @override
  Future<void> rename(File from, String to) async {
    _step('rename ${from.path}');
    // Every rename of a move crosses the two folders, except the one that
    // gives a finished copy its name.
    if (copying && !from.path.endsWith('.part')) {
      throw FileSystemException('cross-device link', from.path);
    }
    await super.rename(from, to);
  }

  @override
  Future<void> copy(File from, String to) async {
    // A copy cut short leaves a part of the file behind.
    _step(
      'copy ${from.path}',
      halfDone: () {
        final bytes = from.readAsBytesSync();
        File(to).writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
      },
    );
    await super.copy(from, to);
  }

  @override
  Future<void> delete(File file) async {
    _step('delete ${file.path}');
    await super.delete(file);
  }

  @override
  void renameSync(File from, String to) {
    _step('rename ${from.path}');
    super.renameSync(from, to);
  }

  @override
  void deleteSync(File file) {
    _step('delete ${file.path}');
    super.deleteSync(file);
  }

  @override
  void commit(File written, String path) {
    _step('commit $path');
    super.commit(written, path);
  }
}

const _files = [
  '繁體/甲/甲 第1卷.epub',
  '繁體/甲/甲 第2卷.epub',
  '繁體/乙/乙 第1卷.epub',
  '简体/甲/甲 第1卷.epub',
  '简体/丙 🚀/丙.epub',
];

String _content(String rel) => '$rel\n' * 50;

/// One library of [_files] in a fresh folder.
class _World {
  final Database db = openMemoryDatabase();
  final Directory tmp = Directory.systemTemp.createTempSync('fault_test');
  late final String data = p.join(tmp.path, 'data');
  late final String from = p.join(data, 'library');
  late final String to = p.join(tmp.path, 'books');

  _World() {
    for (final rel in _files) {
      db.execute(
        'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
        'chapter_count, variant, file_path, created_at) '
        "VALUES (1, '書', 'v', 'v', 1, 'tw', ?, ?)",
        [rel, nowIso()],
      );
      file(from, rel)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(_content(rel));
    }
  }

  File file(String root, String rel) =>
      File(p.joinAll([root, ...p.posix.split(rel)]));

  /// Every folder and file under [tmp] by relative path; null for a folder.
  Map<String, List<int>?> read() => {
    for (final e in tmp.listSync(recursive: true))
      p.relative(e.path, from: tmp.path): e is File
          ? e.readAsBytesSync()
          : null,
  };

  void restore(Map<String, List<int>?> state) {
    for (final e in tmp.listSync()) {
      e.deleteSync(recursive: true);
    }
    for (final MapEntry(:key, :value) in state.entries) {
      final path = p.join(tmp.path, key);
      if (value == null) {
        Directory(path).createSync(recursive: true);
      } else {
        File(path)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(value);
      }
    }
  }

  void close() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

Future<void> _settle(LibraryLocation l) async {
  final watch = Stopwatch()..start();
  while (l.moving) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('move never ended');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

/// What broke, by fault index. [leftovers] holds the one known case apart:
/// originals left in the old folder once the move was recorded.
class _Outcome {
  final broken = <String>[];
  final leftovers = <String>[];
  int operations = 0;
}

Future<_Outcome> _run({required bool copying, required _Fault fault}) async {
  final outcome = _Outcome();
  // Count the operations of a move without a fault.
  final clean = _World();
  final counter = _FaultOps(copying: copying, snapshot: () {});
  final l = LibraryLocation(clean.data, configurable: true, fileOps: counter);
  l.moveTo(clean.to, db: clean.db, busy: () => false);
  await _settle(l);
  expect(l.dir, clean.to);
  outcome.operations = counter.count;
  clean.close();

  for (var k = 0; k < outcome.operations; k++) {
    final world = _World();
    try {
      await _case(world, outcome, k, copying: copying, fault: fault);
    } finally {
      world.close();
    }
  }
  return outcome;
}

Future<void> _case(
  _World world,
  _Outcome outcome,
  int k, {
  required bool copying,
  required _Fault fault,
}) async {
  Map<String, List<int>?>? atCrash;
  final ops = _FaultOps(
    copying: copying,
    at: k,
    fault: fault,
    snapshot: () => atCrash = world.read(),
  );
  var location = LibraryLocation(world.data, configurable: true, fileOps: ops);
  try {
    location.moveTo(world.to, db: world.db, busy: () => false);
    await _settle(location);
  } on LibraryMoveException {
    // The fault hit the mark written before any file moves.
  }
  final what = 'k=$k (${ops.failed?.replaceAll(world.tmp.path, '')})';
  if (ops.failed == null) {
    outcome.broken.add('k=$k: no operation failed');
    return;
  }
  if (fault == _Fault.crash) {
    world.restore(atCrash!);
    location = LibraryLocation(world.data, configurable: true, db: world.db);
  }

  void broke(String message) => outcome.broken.add('$what: $message');

  // After the fault and, for a crash, the restart.
  final current = location.dir;
  if (current != world.from && current != world.to) {
    broke('library is at $current');
    return;
  }
  final other = current == world.from ? world.to : world.from;
  for (final rel in _files) {
    final here = world.file(current, rel);
    if (!here.existsSync() || here.readAsStringSync() != _content(rel)) {
      broke('$rel is missing or damaged in the current folder');
    }
    // A complete second copy may stay; a damaged one may not.
    final there = world.file(other, rel);
    if (there.existsSync() && there.readAsStringSync() != _content(rel)) {
      broke('$rel is damaged in the other folder');
    }
  }
  final parts = world.read().keys.where((k) => k.endsWith('.part'));
  if (parts.isNotEmpty) broke('left ${parts.join(', ')}');

  // The same move again, unless this one already got there.
  if (current == world.from) {
    final again = LibraryLocation(world.data, configurable: true, db: world.db);
    try {
      again.moveTo(world.to, db: world.db, busy: () => false);
      await _settle(again);
    } on LibraryMoveException catch (e) {
      broke('repeating the move is refused: $e');
      return;
    }
    if (again.dir != world.to) broke('repeating the move failed');
  }
  // An original that could not be deleted goes at the next start.
  if (fault == _Fault.error && current == world.to) {
    LibraryLocation(world.data, configurable: true, db: world.db);
  }
  for (final rel in _files) {
    final moved = world.file(world.to, rel);
    if (!moved.existsSync() || moved.readAsStringSync() != _content(rel)) {
      broke('$rel is not whole at the target in the end');
    }
    if (world.file(world.from, rel).existsSync()) {
      (current == world.to ? outcome.leftovers : outcome.broken).add(
        '$what: $rel is still in the old folder',
      );
    }
  }
}

void main() {
  for (final copying in [false, true]) {
    for (final fault in _Fault.values) {
      final mode =
          '${copying ? 'forced copy' : 'same drive'}, '
          '${fault == _Fault.error ? 'an operation throws' : 'crash'}';
      // Both tests below read one run of the mode.
      Future<_Outcome>? cached;
      Future<_Outcome> outcome() =>
          cached ??= _run(copying: copying, fault: fault);

      test('$mode: the library stays whole at every step', () async {
        final result = await outcome();
        // Guards against a seam that no longer sees the operations.
        expect(result.operations, greaterThan(_files.length));
        expect(result.broken, isEmpty);
      });

      test(
        '$mode: no originals stay in the old folder',
        () async => expect((await outcome()).leftovers, isEmpty),
      );
    }
  }
}
