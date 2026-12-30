import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../epub/postprocess.dart';
import '../epub/quality.dart';
import '../text/opencc.dart';
import '../text/script.dart';
import 'download_record.dart';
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
    final desired = await libraryPath(
      first['book_title'] as String,
      p.posix.basename(path),
      script,
    );
    String place() => placeLibraryFile(
      db,
      libraryDir: libraryDir,
      desired: desired,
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
    final folder = Directory(p.join(libraryDir, p.posix.dirname(place())));
    // The outermost folder this conversion creates, removed again on failure.
    Directory? newFolder;
    for (var d = folder; !d.existsSync(); d = d.parent) {
      newFolder = d;
    }
    folder.createSync(recursive: true);
    // A name of its own: two conversions of one file must not write to the
    // same temporary file.
    final temp = File(
      p.join(folder.path, '${p.posix.basename(desired)}.${_partSerial++}.part'),
    );
    try {
      await _convert(source.path, temp.path, script);
    } catch (_) {
      if (temp.existsSync()) temp.deleteSync();
      _removeIfEmpty(newFolder);
      rethrow;
    }
    // The records the copy is made from must still be the file's: a
    // download that replaced the source meanwhile recorded another file,
    // and a copy of the old one would be published under its metadata.
    if (!_sameRecords(db, path, rows)) {
      temp.deleteSync();
      _removeIfEmpty(newFolder);
      continue;
    }
    // Chosen only now: the conversion took seconds, and a download that
    // finished meanwhile may hold the name that was free before. Placing
    // again gives that file's name a label instead of overwriting it.
    final target = place();
    final out = File(p.join(libraryDir, target));
    out.parent.createSync(recursive: true);
    temp.renameSync(out.path);

    replaceDownloadRecords(db, target, out.lengthSync(), [
      for (final r in rows)
        DownloadRecord(
          source: r['source'] as String,
          bookId: r['book_id'] as int,
          bookTitle: r['book_title'] as String,
          volumeName: r['volume_name'] as String,
          volumeKey: r['volume_key'] as String,
          chapterCount: r['chapter_count'] as int,
          variant: script.variant,
          merged: r['merged'] == 1,
          jobId: null,
          editions: r['editions'] as String,
          editionInferred: r['edition_inferred'] == 1,
          sources: r['sources'] as String,
          images: r['images'] as int?,
          missingImages: r['missing_images'] as int?,
        ),
    ]);
    created++;
  }
  return created;
}

/// Whether the records of the file at [path] are still [rows].
bool _sameRecords(Database db, String path, List<Row> rows) {
  final now = db.select(
    'SELECT id, created_at FROM downloads WHERE file_path = ? ORDER BY id',
    [path],
  );
  final before = [...rows]
    ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
  if (now.length != before.length) return false;
  for (var i = 0; i < now.length; i++) {
    if (now[i]['id'] != before[i]['id'] ||
        now[i]['created_at'] != before[i]['created_at']) {
      return false;
    }
  }
  return true;
}

/// Removes [folder], which a conversion created, when no file is in it.
void _removeIfEmpty(Directory? folder) {
  if (folder != null &&
      folder.existsSync() &&
      folder.listSync(recursive: true).whereType<File>().isEmpty) {
    folder.deleteSync(recursive: true);
  }
}

/// Distinguishes the temporary files of this process's conversions.
var _partSerial = 0;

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

final _partFile = RegExp(r'\.epub(\.\d+)?\.part$');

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
        if (_partFile.hasMatch(f.path) &&
            f.lastModifiedSync().isBefore(cutoff)) {
          f.deleteSync();
        }
      }
    }
  } on FileSystemException {
    // A cleanup that fails must not stop the conversion.
  }
}
