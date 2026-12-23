import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../text/display_text.dart';
import '../text/script.dart';
import 'placement.dart';

/// Marker the old layout added to a Simplified file whose name matched its
/// Traditional sibling.
const _oldSimplifiedMark = '（簡）';

/// Moves files recorded in the old layout (one Traditional folder per work
/// for both scripts) under the per-script roots of [Script], renaming
/// Simplified folders and files into Simplified. Safe to run at every start;
/// returns the number of files moved.
Future<int> migrateLibraryLayout(
  Database db,
  String libraryDir, {
  TextConverter? toSimplified,
}) async {
  final roots = [for (final s in Script.values) '${s.root}/'];
  final rows = [
    for (final r in db.select(
      'SELECT file_path, MIN(variant) variant FROM downloads GROUP BY file_path',
    ))
      if (!roots.any((root) => (r['file_path'] as String).startsWith(root)))
        (path: r['file_path'] as String, variant: r['variant'] as String),
  ];
  if (rows.isEmpty) return 0;

  final simplified = [
    for (final r in rows)
      if (Script.fromVariant(r.variant) != Script.traditional) r,
  ];
  final texts = [
    for (final r in simplified) ...[
      p.posix.dirname(r.path),
      _withoutMark(p.posix.basenameWithoutExtension(r.path)),
    ],
  ];
  final converted = texts.isEmpty
      ? const <String>[]
      : await (toSimplified ?? Script.simplified.convert)(texts);
  final simplifiedPaths = <String, String>{
    for (var i = 0; i < simplified.length; i++)
      simplified[i].path: p.posix.join(
        Script.simplified.root,
        converted[2 * i],
        '${converted[2 * i + 1]}${p.extension(simplified[i].path)}',
      ),
  };

  var moved = 0;
  for (final r in rows) {
    final from = File(p.join(libraryDir, r.path));
    final desired =
        simplifiedPaths[r.path] ??
        p.posix.join(Script.traditional.root, r.path);
    // A crash between the rename and the database update leaves the file at
    // its new place while the row still names the old one. Adopt it instead
    // of moving the row to a numbered name next to it.
    final adopt =
        !from.existsSync() &&
        File(p.join(libraryDir, desired)).existsSync() &&
        db.select('SELECT 1 FROM downloads WHERE file_path = ? LIMIT 1', [
          desired,
        ]).isEmpty;
    // Numbered from (2): the file already there is the first.
    final target = adopt
        ? desired
        : freeLibraryPath(db, libraryDir, desired, (n) => '(${n + 1})');
    final to = File(p.join(libraryDir, target));
    if (from.existsSync()) {
      to.parent.createSync(recursive: true);
      from.renameSync(to.path);
      final oldDir = from.parent;
      if (oldDir.existsSync() && oldDir.listSync().isEmpty) {
        oldDir.deleteSync();
      }
    }
    db.execute('UPDATE downloads SET file_path = ? WHERE file_path = ?', [
      target,
      r.path,
    ]);
    moved++;
  }
  return moved;
}

String _withoutMark(String base) => base.endsWith(_oldSimplifiedMark)
    ? base.substring(0, base.length - _oldSimplifiedMark.length)
    : base;
