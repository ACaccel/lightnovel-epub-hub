import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../bundle.dart';
import 'work_key.dart';

/// The catalog snapshot shipped with the program.
///
/// Building a source's catalog from the sites takes hours, because they limit
/// the request rate. A new installation starts from this snapshot instead, so
/// search works at once, and the indexers then bring it up to date like any
/// other catalog that was last read at the snapshot's time.
///
/// The file is gzip-compressed JSON:
/// `{format, exportedAt, keysVersion, columns, sources: {<source>: [[...]]}}`,
/// each row holding the values of `columns` in order.

/// Bumped when the file layout changes; other versions are ignored.
const seedFormat = 1;

/// The book columns a snapshot carries. `indexed_at` is set on import, and
/// books a source no longer lists (`missing_at`) are left out.
const _columns = [
  'id',
  'title',
  'title_norm',
  'author',
  'author_norm',
  'tags',
  'tags_norm',
  'status',
  'words',
  'rating',
  'intro',
  'cover_url',
  'update_rank',
  'blocked',
  'work_key',
  'web',
];

/// Where the snapshot is looked for; a missing file only means the catalogs
/// are built from the sites.
final String catalogSeedPath =
    Platform.environment['CATALOG_SEED'] ??
    inBundle(r'seed\catalog.json.gz') ??
    'seed/catalog.json.gz';

/// Writes every listed book of [db] to [out] and returns the number per
/// source.
Map<String, int> exportCatalogSeed(Database db, File out, {DateTime? now}) {
  final sources = <String, List<List<Object?>>>{};
  final rows = db.select(
    'SELECT source, ${_columns.join(', ')} FROM books '
    'WHERE missing_at IS NULL ORDER BY source, id',
  );
  for (final row in rows) {
    sources.putIfAbsent(row['source'] as String, () => []).add([
      for (final column in _columns) row[column],
    ]);
  }
  final stored = db.select(
    "SELECT value FROM kv WHERE key = 'catalog.keys_version'",
  );
  final document = {
    'format': seedFormat,
    'exportedAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
    'keysVersion': stored.isEmpty
        ? null
        : int.tryParse(stored.first['value'] as String),
    'columns': _columns,
    'sources': sources,
  };
  out.parent.createSync(recursive: true);
  out.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode(document))));
  return {for (final e in sources.entries) e.key: e.value.length};
}

/// The number of books per source in the snapshot at [file]; throws when the
/// file cannot be used.
Map<String, int> readCatalogSeedCounts(File file) => {
  for (final e in _read(file).sources.entries) e.key: e.value.length,
};

/// Fills the catalog of every source in [sources] that was never indexed
/// (no books and no index bookkeeping) from the snapshot at [file], and
/// records the snapshot's time as that source's last full pass. Returns the
/// number of books added per source; empty when there is nothing to do or no
/// usable snapshot.
Map<String, int> importCatalogSeed(
  Database db,
  File file, {
  required Iterable<String> sources,
}) {
  final fresh = [
    for (final source in sources)
      if (_neverIndexed(db, source)) source,
  ];
  if (fresh.isEmpty || !file.existsSync()) return {};
  final seed = _read(file);
  final added = <String, int>{};
  db.execute('BEGIN');
  try {
    final names = seed.columns.join(', ');
    final marks = List.filled(seed.columns.length, '?').join(', ');
    final insert = db.prepare(
      'INSERT INTO books (source, $names, indexed_at) '
      'VALUES (?, $marks, ?)',
    );
    try {
      for (final source in fresh) {
        final rows = seed.sources[source];
        if (rows == null || rows.isEmpty) continue;
        for (final row in rows) {
          insert.execute([source, ...row, seed.exportedAt]);
        }
        db.execute('INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)', [
          'catalog.$source.full.done_at',
          seed.exportedAt,
        ]);
        added[source] = rows.length;
      }
    } finally {
      insert.close();
    }
    // Keys made by other rules are recomputed by refreshCatalogKeys, which
    // compares this version; an empty catalog has none recorded yet.
    final keysVersion = seed.keysVersion ?? catalogKeysVersion;
    if (added.isNotEmpty) {
      db.execute(
        "INSERT OR IGNORE INTO kv (key, value) VALUES ('catalog.keys_version', ?)",
        ['$keysVersion'],
      );
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
  return added;
}

bool _neverIndexed(Database db, String source) =>
    db.select('SELECT 1 FROM books WHERE source = ? LIMIT 1', [
      source,
    ]).isEmpty &&
    db.select("SELECT 1 FROM kv WHERE key LIKE ? ESCAPE '\\' LIMIT 1", [
      'catalog.${source.replaceAll('_', r'\_').replaceAll('%', r'\%')}.%',
    ]).isEmpty;

typedef _Seed = ({
  String exportedAt,
  int? keysVersion,
  List<String> columns,
  Map<String, List<List<Object?>>> sources,
});

_Seed _read(File file) {
  final document = jsonDecode(utf8.decode(gzip.decode(file.readAsBytesSync())));
  if (document is! Map || document['format'] != seedFormat) {
    throw const FormatException('unsupported catalog snapshot format');
  }
  final columns = (document['columns'] as List).cast<String>();
  // Column names go into SQL text, so only the known ones are accepted.
  if (columns.any((c) => !_columns.contains(c)) ||
      !_columns.take(2).every(columns.contains)) {
    throw const FormatException('unexpected catalog snapshot columns');
  }
  final exportedAt = document['exportedAt'] as String;
  DateTime.parse(exportedAt);
  return (
    exportedAt: exportedAt,
    keysVersion: document['keysVersion'] as int?,
    columns: columns,
    sources: {
      for (final e in (document['sources'] as Map).entries)
        e.key as String: [
          for (final row in e.value as List) (row as List).cast<Object?>(),
        ],
    },
  );
}
