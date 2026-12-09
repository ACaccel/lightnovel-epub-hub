import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../epub/quality.dart';

/// What makes two library files the same download: a new file with the same
/// identity replaces the old one, anything else is kept side by side.
class FileIdentity {
  final String source;
  final int bookId;

  /// `tw` or `original` (downloads.variant).
  final String variant;

  /// [VolumeQuality.editionCodes].
  final String editions;
  final bool merged;
  final Set<String> volumeKeys;

  const FileIdentity({
    required this.source,
    required this.bookId,
    required this.variant,
    required this.editions,
    required this.merged,
    required this.volumeKeys,
  });
}

/// Most file systems allow 255 bytes per name; the margin leaves room for
/// suffixes added by tools that copy the library.
const int maxFileNameBytes = 240;

/// Library path (relative to [libraryDir]) for a new file whose preferred
/// path is [desired].
///
/// A file with the same [identity] is replaced in place, wherever it lives.
/// Otherwise the preferred path is used when free; when another source,
/// edition or download holds it, the name gets [label] (for example
/// `［台版・輕小說文庫］`), then a counter. Existing files are never renamed.
String placeLibraryFile(
  Database db, {
  required String libraryDir,
  required String desired,
  required FileIdentity identity,
  required String label,
}) {
  final same = _sameIdentityPaths(db, identity);
  if (same.isNotEmpty) return same.contains(desired) ? desired : same.first;

  bool free(String path) =>
      db.select('SELECT 1 FROM downloads WHERE file_path = ? LIMIT 1', [
        path,
      ]).isEmpty &&
      !File(p.join(libraryDir, path)).existsSync();

  if (free(desired)) return desired;
  final folder = p.posix.dirname(desired);
  final name = p.posix.basename(desired);
  for (var n = 1; ; n++) {
    final suffix = n == 1 ? '［$label］' : '［$label］($n)';
    final candidate = p.posix.join(folder, fileNameWithSuffix(name, suffix));
    if (free(candidate)) return candidate;
  }
}

List<String> _sameIdentityPaths(Database db, FileIdentity identity) {
  final rows = db.select(
    'SELECT file_path, GROUP_CONCAT(volume_key, char(1)) keys FROM downloads '
    'WHERE source = ? AND book_id = ? AND variant = ? AND editions = ? '
    'AND merged = ? GROUP BY file_path ORDER BY MAX(created_at) DESC',
    [
      identity.source,
      identity.bookId,
      identity.variant,
      identity.editions,
      identity.merged ? 1 : 0,
    ],
  );
  return [
    for (final r in rows)
      if (_sameSet(
        (r['keys'] as String).split('\u0001').toSet(),
        identity.volumeKeys,
      ))
        r['file_path'] as String,
  ];
}

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

/// Label telling a file apart from others of the same volume: its editions
/// (版本不明 when none was found) and the source's display name.
String placementLabel(List<Edition> editions, String sourceLabel) {
  final edition = editions.isEmpty
      ? '版本不明'
      : editions.map((e) => e.label).join('+');
  return '$edition・$sourceLabel';
}

/// Inserts [suffix] before the extension, shortening the base so the whole
/// name stays within [maxBytes] of UTF-8.
String fileNameWithSuffix(
  String name,
  String suffix, {
  int maxBytes = maxFileNameBytes,
}) {
  final ext = p.extension(name);
  var base = p.basenameWithoutExtension(name);
  final room = maxBytes - utf8.encode('$suffix$ext').length;
  var runes = base.runes.toList();
  while (runes.isNotEmpty && utf8.encode(base).length > room) {
    runes = runes.sublist(0, runes.length - 1);
    base = String.fromCharCodes(runes).trimRight();
  }
  return '$base$suffix$ext';
}
