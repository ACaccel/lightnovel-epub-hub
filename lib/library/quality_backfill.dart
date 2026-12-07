import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../epub/quality.dart';

/// Reads quality signals for library files recorded before they existed.
///
/// Files missing from disk are left unanalysed. Returns the number of files
/// analysed.
Future<int> backfillQuality(Database db, String libraryDir) async {
  final paths = [
    for (final r in db.select(
      'SELECT DISTINCT file_path FROM downloads WHERE images IS NULL',
    ))
      r['file_path'] as String,
  ];
  var analysed = 0;
  for (final path in paths) {
    final file = File(p.join(libraryDir, path));
    if (!file.existsSync()) continue;
    final VolumeQuality quality;
    try {
      quality = analyzeEpub(await file.readAsBytes());
    } catch (e) {
      // A damaged file must not stop the rest of the library.
      stderr.writeln('quality backfill: skipped $path: $e');
      continue;
    }
    db.execute(
      'UPDATE downloads SET editions = ?, sources = ?, images = ?, '
      'missing_images = ? WHERE file_path = ?',
      [
        quality.editionCodes,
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
