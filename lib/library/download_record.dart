import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';

/// One volume of a library file, as a row of `downloads`.
class DownloadRecord {
  final String source;
  final int bookId;
  final String bookTitle;
  final String volumeName;
  final String volumeKey;
  final int chapterCount;

  /// `tw` or `original`.
  final String variant;
  final bool merged;

  /// The job that downloaded the file; null for a converted copy.
  final int? jobId;

  /// [VolumeQuality.editionCodes], whether they were inferred, and the
  /// encoded credit sources.
  final String editions;
  final bool editionInferred;
  final String sources;
  final int? images;
  final int? missingImages;

  const DownloadRecord({
    required this.source,
    required this.bookId,
    required this.bookTitle,
    required this.volumeName,
    required this.volumeKey,
    required this.chapterCount,
    required this.variant,
    required this.merged,
    required this.jobId,
    required this.editions,
    required this.editionInferred,
    required this.sources,
    required this.images,
    required this.missingImages,
  });
}

/// Records the library file at [filePath] (relative, with `/`) as holding
/// [volumes], in place of whatever was recorded for that path: a file that
/// is written again replaces its old records.
void replaceDownloadRecords(
  Database db,
  String filePath,
  int fileSize,
  Iterable<DownloadRecord> volumes,
) {
  db.execute('BEGIN');
  try {
    db.execute('DELETE FROM downloads WHERE file_path = ?', [filePath]);
    final createdAt = nowIso();
    for (final v in volumes) {
      db.execute(
        'INSERT INTO downloads (source, book_id, book_title, volume_name, '
        'volume_key, chapter_count, variant, merged, file_path, file_size, '
        'job_id, created_at, editions, edition_inferred, sources, images, '
        'missing_images) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          v.source,
          v.bookId,
          v.bookTitle,
          v.volumeName,
          v.volumeKey,
          v.chapterCount,
          v.variant,
          v.merged ? 1 : 0,
          filePath,
          fileSize,
          v.jobId,
          createdAt,
          v.editions,
          v.editionInferred ? 1 : 0,
          v.sources,
          v.images,
          v.missingImages,
        ],
      );
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

/// The library files the database records, as native relative paths in
/// order. A path that [safeLibraryPath] refuses is left out: nothing that
/// moves, exports or deletes recorded files may reach outside the library.
List<String> recordedLibraryFiles(Database db) => [
  for (final r in db.select(
    'SELECT DISTINCT file_path FROM downloads ORDER BY file_path',
  ))
    ?safeLibraryPath(r['file_path'] as String),
];

/// [rel], a library path as stored in the database (`/`-separated), as a
/// native relative path; null when it is not a plain relative path to an
/// EPUB inside the library.
String? safeLibraryPath(String rel) {
  final parts = p.posix.split(rel);
  final safe =
      rel.isNotEmpty &&
      !p.posix.isAbsolute(rel) &&
      !rel.contains('\\') &&
      !rel.contains(':') &&
      parts.every((s) => s.isNotEmpty && s != '.' && s != '..') &&
      rel.toLowerCase().endsWith('.epub');
  return safe ? p.joinAll(parts) : null;
}
