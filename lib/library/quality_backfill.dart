import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../epub/quality.dart';

/// Whether [source] files the book under its web novels (`books.web`).
bool isWebNovel(Database db, String source, int bookId) => db.select(
  'SELECT 1 FROM books WHERE source = ? AND id = ? AND web = 1',
  [source, bookId],
).isNotEmpty;

/// Reads quality signals for library files that are not analysed yet:
/// recorded before they existed, or marked again by a schema migration.
///
/// Files missing from disk are left unanalysed. Returns the number of files
/// analysed.
Future<int> backfillQuality(Database db, String libraryDir) async {
  final files = db.select(
    'SELECT file_path, MIN(source) source, MIN(book_id) book_id '
    'FROM downloads WHERE images IS NULL GROUP BY file_path',
  );
  var analysed = 0;
  for (final r in files) {
    final path = r['file_path'] as String;
    final file = File(p.join(libraryDir, path));
    if (!file.existsSync()) continue;
    final VolumeQuality quality;
    try {
      quality = await _analyze(file.path);
    } catch (e) {
      // A damaged file must not stop the rest of the library.
      stderr.writeln('quality backfill: skipped $path: $e');
      continue;
    }
    final stored = storedEditions(
      quality,
      webNovel: isWebNovel(db, r['source'] as String, r['book_id'] as int),
    );
    db.execute(
      'UPDATE downloads SET editions = ?, edition_inferred = ?, sources = ?, '
      'images = ?, missing_images = ? WHERE file_path = ?',
      [
        stored.editions.map((e) => e.code).join(','),
        stored.inferred ? 1 : 0,
        encodeSources(quality.sources),
        quality.images,
        quality.missingImages,
        path,
      ],
    );
    analysed++;
  }
  return analysed;
}

/// Reads the quality signals of the EPUB at [path] in another isolate:
/// unpacking and scanning a book blocks for a moment, and a library has
/// many, so here it would stall every request of the server meanwhile.
Future<VolumeQuality> _analyze(String path) =>
    Isolate.run(() => analyzeEpub(File(path).readAsBytesSync()));
