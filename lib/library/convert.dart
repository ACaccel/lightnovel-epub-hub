import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../epub/postprocess.dart';
import '../epub/quality.dart';
import '../text/opencc.dart';
import '../text/script.dart';
import 'folder_names.dart';
import 'placement.dart';

/// Makes [script] copies of the library files at [paths] by converting the
/// finished EPUBs, so a reader of the other script needs no re-download.
/// Files already in [script] are skipped. Returns the number of new files.
Future<int> convertLibraryFiles(
  Database db,
  String libraryDir,
  Iterable<String> paths,
  Script script, {
  required String Function(String source) sourceLabel,
}) async {
  _sweepPartFiles(libraryDir, script);
  var created = 0;
  for (final path in paths.toSet()) {
    final rows = db.select('SELECT * FROM downloads WHERE file_path = ?', [
      path,
    ]);
    if (rows.isEmpty || rows.first['variant'] == script.variant) continue;
    final source = File(p.join(libraryDir, path));
    if (!source.existsSync()) continue;
    final first = rows.first;
    final editions = first['editions'] as String;
    final target = placeLibraryFile(
      db,
      libraryDir: libraryDir,
      desired: await libraryPath(
        first['book_title'] as String,
        p.posix.basename(path),
        script,
      ),
      identity: FileIdentity(
        source: first['source'] as String,
        bookId: first['book_id'] as int,
        variant: script.variant,
        editions: editions,
        merged: first['merged'] == 1,
        volumeKeys: {for (final r in rows) r['volume_key'] as String},
      ),
      label: placementLabel(
        parseEditions(editions),
        sourceLabel(first['source'] as String),
      ),
    );
    final out = File(p.join(libraryDir, target));
    // The outermost folder this conversion creates, removed again on failure.
    Directory? newFolder;
    for (var d = out.parent; !d.existsSync(); d = d.parent) {
      newFolder = d;
    }
    out.parent.createSync(recursive: true);
    final temp = File('${out.path}.part');
    try {
      await _convert(source.path, temp.path, script);
    } catch (_) {
      if (temp.existsSync()) temp.deleteSync();
      if (newFolder != null &&
          newFolder.listSync(recursive: true).whereType<File>().isEmpty) {
        newFolder.deleteSync(recursive: true);
      }
      rethrow;
    }
    temp.renameSync(out.path);

    db.execute('BEGIN');
    try {
      db.execute('DELETE FROM downloads WHERE file_path = ?', [target]);
      for (final r in rows) {
        db.execute(
          'INSERT INTO downloads (source, book_id, book_title, volume_name, '
          'volume_key, chapter_count, variant, merged, file_path, file_size, '
          'job_id, created_at, editions, edition_inferred, sources, images, '
          'missing_images) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?, ?, ?)',
          [
            r['source'],
            r['book_id'],
            r['book_title'],
            r['volume_name'],
            r['volume_key'],
            r['chapter_count'],
            script.variant,
            r['merged'],
            target,
            out.lengthSync(),
            nowIso(),
            r['editions'],
            r['edition_inferred'],
            r['sources'],
            r['images'],
            r['missing_images'],
          ],
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    created++;
  }
  return created;
}

/// Converts the EPUB at [input] into [script] at [output] in another
/// isolate: unpacking, parsing and repacking a whole book blocks for
/// seconds, which here would stall every request of the server meanwhile.
Future<void> _convert(String input, String output, Script script) {
  // Top-level state is per isolate, so the configured tool is handed over.
  final bin = openccBin;
  return Isolate.run(() async {
    openccBin = bin;
    await convertEpubScript(input, output, script: script);
  });
}

/// Removes `.epub.part` files that a crash left in [script]'s folders. They
/// are never reused or listed, so nothing else would delete them. Recent
/// ones may belong to a conversion that is still running.
void _sweepPartFiles(String libraryDir, Script script) {
  final root = Directory(p.join(libraryDir, script.root));
  if (!root.existsSync()) return;
  final cutoff = DateTime.now().subtract(const Duration(hours: 1));
  try {
    for (final folder in root.listSync().whereType<Directory>()) {
      for (final f in folder.listSync().whereType<File>()) {
        if (f.path.endsWith('.epub.part') &&
            f.lastModifiedSync().isBefore(cutoff)) {
          f.deleteSync();
        }
      }
    }
  } on FileSystemException {
    // A cleanup that fails must not stop the conversion.
  }
}
