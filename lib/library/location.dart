import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// A move the user cannot start; [conflict] marks the ones that may succeed
/// later (something else is running), the rest need another folder.
class LibraryMoveException implements Exception {
  final String message;
  final bool conflict;
  const LibraryMoveException(this.message, {this.conflict = false});

  @override
  String toString() => message;
}

/// Where the library files live.
///
/// The service keeps them in `DATA_DIR/library`. The Windows build lets the
/// user choose another folder, e.g. on a larger drive. The choice is stored in
/// `DATA_DIR/library.json` rather than the database, so an export taken to
/// another computer never points at a folder that exists only here.
///
/// A chosen folder may hold other files; only the files the database records
/// are ever moved, listed or deleted.
class LibraryLocation {
  final String dataDir;

  /// False for the service, whose library is a mounted volume.
  final bool configurable;

  /// The Windows build's folder, whose program files an update replaces;
  /// null elsewhere.
  final String? programDir;

  /// Called when a move ends, moved or not, so held work can resume.
  void Function()? onMoveEnded;

  String _dir;
  _Move? _move;
  String? _error;

  /// [db], when given, lets a move that a previous run left half done be
  /// put back (see [_recover]).
  LibraryLocation(
    this.dataDir, {
    this.configurable = false,
    this.programDir,
    Database? db,
  }) : _dir = p.join(dataDir, 'library') {
    if (!configurable) return;
    final config = _read();
    _dir = config.dir ?? defaultDir;
    final moving = config.moving;
    if (moving != null && db != null) {
      _recover(db, moving, chosen: config.dir != null);
    }
  }

  String get defaultDir => p.join(dataDir, 'library');
  String get dir => _dir;
  String get _configPath => p.join(dataDir, 'library.json');

  /// False when a chosen folder is gone, e.g. on a drive that is not
  /// plugged in. The default folder is created whenever a file lands in it.
  bool get available =>
      p.equals(_dir, defaultDir) || Directory(_dir).existsSync();

  bool get moving => _move != null;

  /// Whether files may be added or removed now.
  bool get ready => available && !moving;

  Map<String, Object?> toJson() => {
    'dir': _dir,
    'defaultDir': defaultDir,
    'available': available,
    'moving': _move?.toJson(),
    'error': _error,
  };

  /// The chosen folder, and the target of a move that has not finished.
  ({String? dir, String? moving}) _read() {
    String? path(Object? v) =>
        v is String && p.isAbsolute(v) ? p.normalize(v) : null;
    try {
      final json = jsonDecode(File(_configPath).readAsStringSync());
      if (json is! Map) return (dir: null, moving: null);
      return (dir: path(json['dir']), moving: path(json['moving']));
    } on FileSystemException {
      return (dir: null, moving: null);
    } on FormatException {
      stderr.writeln('ignoring $_configPath: not valid JSON');
      return (dir: null, moving: null);
    }
  }

  /// Writes the chosen folder ([dir] null: none, so the default) and the
  /// target of a move under way; with neither, the file goes.
  void _write(String? dir, {String? moving}) {
    if (dir == null && moving == null) {
      final f = File(_configPath);
      if (f.existsSync()) f.deleteSync();
      return;
    }
    final tmp = File('$_configPath.tmp')
      ..writeAsStringSync(jsonEncode({'dir': ?dir, 'moving': ?moving}));
    tmp.renameSync(_configPath);
  }

  /// Puts back the files a move renamed before the program was stopped
  /// (closed, crashed, or the computer shut down) ahead of recording the new
  /// folder: a recorded file missing here but present at [target] is renamed
  /// back. Copies to another drive kept their originals here, so they are
  /// left alone. Afterwards the library is whole here again and the user can
  /// repeat the move, which reuses identical copies at [target].
  void _recover(Database db, String target, {required bool chosen}) {
    var failed = 0;
    final moved = <File>[];
    for (final rel in _recordedFiles(db)) {
      final here = File(p.join(_dir, rel));
      final there = File(p.join(target, rel));
      try {
        if (here.existsSync() || !there.existsSync()) continue;
        here.parent.createSync(recursive: true);
        there.renameSync(here.path);
        moved.add(there);
      } on FileSystemException catch (e) {
        failed++;
        stderr.writeln('cannot put back ${there.path}: $e');
      }
    }
    _pruneParents(moved, target);
    if (failed > 0) {
      // The mark stays for the next start; repeating the move to the same
      // folder also completes it (see [_plan]).
      _error =
          '上次搬移書庫到 $target 沒有完成，有 $failed 個檔案無法放回原位置，'
          '請再搬移一次到同一個資料夾';
      return;
    }
    try {
      _write(chosen ? _dir : null);
    } on FileSystemException catch (e) {
      stderr.writeln('cannot clear the move from $_configPath: $e');
    }
    _error = '上次搬移書庫到 $target 沒有完成，檔案已放回原位置，可以再搬移一次';
    stderr.writeln('library move to $target was interrupted; files put back');
  }

  static List<String> _recordedFiles(Database db) => [
    for (final r in db.select(
      'SELECT DISTINCT file_path FROM downloads ORDER BY file_path',
    ))
      p.joinAll(p.posix.split(r['file_path'] as String)),
  ];

  /// Checks [target] and starts moving every recorded file there; the move
  /// runs on, reported by [toJson]. Throws [LibraryMoveException] when the
  /// move cannot start. [busy] is true while a download or an import could
  /// add files.
  void moveTo(
    String target, {
    required Database db,
    required bool Function() busy,
  }) {
    if (!configurable) {
      throw const LibraryMoveException('這個版本的書庫位置不能更改');
    }
    if (moving) {
      throw const LibraryMoveException('書庫正在搬移', conflict: true);
    }
    if (busy()) {
      throw const LibraryMoveException(
        '有下載或匯入正在進行，請等它完成或取消後再搬移',
        conflict: true,
      );
    }
    final to = _validTarget(target.trim());
    if (!available) {
      throw const LibraryMoveException('目前的書庫位置無法使用，請先接上它所在的磁碟');
    }
    final created = !Directory(to).existsSync();
    _probeWritable(to);
    final List<_Step> plan;
    try {
      plan = _plan(_recordedFiles(db), to);
    } on LibraryMoveException {
      if (created) _removeIfEmpty(to);
      rethrow;
    }
    final chosen = _read().dir != null;
    // Marked before any file moves, so a start after an interruption knows
    // where the files went (see [_recover]).
    try {
      _write(chosen ? _dir : null, moving: to);
    } on FileSystemException catch (e) {
      if (created) _removeIfEmpty(to);
      throw LibraryMoveException('無法記錄書庫位置：${_describe(e)}');
    }
    _error = null;
    final move = _move = _Move(to, plan.length, created: created);
    unawaited(_run(move, plan, chosen: chosen));
  }

  String _validTarget(String target) {
    if (target.isEmpty ||
        !p.isAbsolute(target) ||
        (Platform.isWindows && p.isRootRelative(target))) {
      throw const LibraryMoveException('請輸入完整的資料夾路徑，例如 D:\\輕小說');
    }
    final to = p.normalize(target);
    if (_replacedByProgram(to)) {
      throw const LibraryMoveException(
        '書庫不能放在程式資料夾裡，更新程式時會被移走；'
        '請選擇程式資料夾以外的位置，或 data 裡的資料夾',
      );
    }
    if (p.equals(to, _dir)) {
      throw const LibraryMoveException('這已經是目前的書庫位置');
    }
    if (p.isWithin(_dir, to) || p.isWithin(to, _dir)) {
      throw const LibraryMoveException('新位置不能在目前的書庫資料夾裡，也不能包含它');
    }
    if (File(to).existsSync()) {
      throw const LibraryMoveException('這個路徑是檔案，不是資料夾');
    }
    return to;
  }

  /// Whether the program replaces or empties [dir]: the program folder
  /// outside `data` (an update moves its entries aside and deletes them) and
  /// the update, job and cache folders in the data folder.
  bool _replacedByProgram(String dir) {
    bool inside(String root) => p.equals(root, dir) || p.isWithin(root, dir);
    if (['update', 'jobs', 'cache'].any((f) => inside(p.join(dataDir, f)))) {
      return true;
    }
    final root = programDir;
    return root != null && inside(root) && !p.isWithin(dataDir, dir);
  }

  static void _probeWritable(String dir) {
    try {
      Directory(dir).createSync(recursive: true);
      File(p.join(dir, '.lightnovel-epub-hub-write-test'))
        ..writeAsStringSync('ok')
        ..deleteSync();
    } on FileSystemException catch (e) {
      throw LibraryMoveException(
        '無法寫入這個資料夾：${e.osError?.message ?? e.message}',
      );
    }
  }

  /// Pairs each recorded file with its new place. A file already at the new
  /// place with the same bytes (left by an interrupted move) is reused; any
  /// other existing file there stops the move, as it is never overwritten.
  /// A file found only at the new place was moved there by an interrupted
  /// move that could not put it back; it counts as moved.
  List<_Step> _plan(List<String> rels, String to) {
    final steps = <_Step>[];
    final taken = <String>[];
    for (final rel in rels) {
      final from = File(p.join(_dir, rel));
      final dest = File(p.join(to, rel));
      if (!from.existsSync()) {
        if (dest.existsSync()) steps.add(_Step(from, dest, moved: true));
        continue;
      }
      if (dest.existsSync()) {
        if (!_sameBytes(from, dest)) {
          taken.add(rel);
          continue;
        }
        steps.add(_Step(from, dest, reuse: true));
      } else {
        steps.add(_Step(from, dest));
      }
    }
    if (taken.isNotEmpty) {
      final names = taken.take(3).join('、');
      throw LibraryMoveException(
        '新位置已經有 ${taken.length} 個同名但內容不同的檔案（$names'
        '${taken.length > 3 ? ' 等' : ''}），請換一個資料夾或先移走它們',
      );
    }
    return steps;
  }

  static bool _sameBytes(File a, File b) {
    if (a.lengthSync() != b.lengthSync()) return false;
    final ra = a.openSync(), rb = b.openSync();
    try {
      while (true) {
        final x = ra.readSync(1 << 16), y = rb.readSync(1 << 16);
        if (x.isEmpty) return true;
        for (var i = 0; i < x.length; i++) {
          if (x[i] != y[i]) return false;
        }
      }
    } finally {
      ra.closeSync();
      rb.closeSync();
    }
  }

  /// Renames each file when the folders share a drive, else copies it. The
  /// originals of copies are deleted only after every file arrived, and a
  /// failure (a full drive, a file in use) puts back what already moved, so
  /// the library is always whole in one of the two places.
  Future<void> _run(
    _Move move,
    List<_Step> steps, {
    required bool chosen,
  }) async {
    final from = _dir;
    final done = [
      for (final s in steps)
        if (s.renamed) s,
    ];
    _Step? current;
    try {
      for (final step in steps) {
        current = step;
        if (!step.reuse && !step.renamed) {
          step.dest.parent.createSync(recursive: true);
          try {
            await step.from.rename(step.dest.path);
            step.renamed = true;
          } on FileSystemException {
            await step.from.copy(step.dest.path);
          }
          done.add(step);
        }
        move.done++;
      }
      current = null;
      _write(move.to);
      _dir = move.to;
    } catch (e) {
      await _rollBack(steps, done, current, move);
      try {
        _write(chosen ? from : null);
      } on FileSystemException catch (e) {
        // The mark stays; the next start checks the files again.
        stderr.writeln('cannot clear the move from $_configPath: $e');
      }
      _error = '搬移失敗，檔案已放回原位置：${_describe(e)}';
      stderr.writeln('library move to ${move.to} failed: $e');
      _end();
      return;
    }
    for (final step in steps) {
      if (step.renamed) continue;
      try {
        if (step.from.existsSync()) step.from.deleteSync();
      } on FileSystemException catch (e) {
        stderr.writeln('cannot delete the old copy ${step.from.path}: $e');
      }
    }
    _pruneParents([for (final s in steps) s.from], from);
    _end();
  }

  void _end() {
    _move = null;
    onMoveEnded?.call();
  }

  /// Puts [done] back and removes what the move made at its target: a
  /// partly copied file, the folders it created, and the target folder
  /// itself when the move created it.
  Future<void> _rollBack(
    List<_Step> steps,
    List<_Step> done,
    _Step? failed,
    _Move move,
  ) async {
    if (failed != null &&
        !failed.reuse &&
        !done.contains(failed) &&
        failed.from.existsSync()) {
      try {
        if (failed.dest.existsSync()) failed.dest.deleteSync();
      } on FileSystemException catch (e) {
        stderr.writeln(
          'cannot remove the partial copy ${failed.dest.path}: $e',
        );
      }
    }
    for (final step in done.reversed) {
      try {
        if (step.renamed) {
          await step.dest.rename(step.from.path);
        } else if (step.dest.existsSync()) {
          await step.dest.delete();
        }
      } on FileSystemException catch (e) {
        stderr.writeln('cannot put back ${step.dest.path}: $e');
      }
    }
    void tidy() {
      _pruneParents([for (final s in steps) s.dest], move.to);
      if (move.created) _removeIfEmpty(move.to);
    }

    tidy();
    // Windows keeps a deleted file listed while another program (often the
    // virus scanner) still holds it, so its folder looks full for a moment.
    if (Platform.isWindows) {
      unawaited(Future.delayed(const Duration(seconds: 3), tidy));
    }
  }

  static void _removeIfEmpty(String dir) {
    try {
      final d = Directory(dir);
      if (d.existsSync() && d.listSync().isEmpty) d.deleteSync();
    } on FileSystemException {
      // Left for the user; an empty folder does no harm.
    }
  }

  static String _describe(Object e) =>
      e is FileSystemException ? (e.osError?.message ?? e.message) : '$e';

  /// Removes the folders of [files] that are left empty, up to [root],
  /// which stays (an empty chosen folder is the user's to delete).
  static void _pruneParents(List<File> files, String root) {
    final dirs = {for (final f in files) f.parent.path};
    for (final dir in dirs) {
      try {
        pruneEmptyParents(dir, root);
      } on FileSystemException catch (e) {
        stderr.writeln('cannot remove the empty folder $dir: $e');
      }
    }
  }
}

/// Deletes [dir] and then each of its parents while it is empty, up to
/// [root], which stays. Throws a [FileSystemException] when a folder cannot
/// be deleted.
void pruneEmptyParents(String dir, String root) {
  var current = dir;
  while (p.isWithin(root, current)) {
    final d = Directory(current);
    if (!d.existsSync() || d.listSync().isNotEmpty) break;
    d.deleteSync();
    current = p.dirname(current);
  }
}

class _Move {
  final String to;
  final int total;

  /// The target folder did not exist before; a failed move removes it.
  final bool created;
  int done = 0;
  _Move(this.to, this.total, {required this.created});

  Map<String, Object?> toJson() => {'to': to, 'done': done, 'total': total};
}

class _Step {
  final File from;
  final File dest;

  /// The same bytes already sit at [dest]; only the original goes.
  final bool reuse;

  /// [from] went to [dest] by a rename, in this move or an interrupted one.
  bool renamed;
  _Step(this.from, this.dest, {this.reuse = false, bool moved = false})
    : renamed = moved;
}
