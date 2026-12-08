import 'package:sqlite3/sqlite3.dart';

import 'normalize.dart';

final _alias = RegExp(r'\s*[(（【\[][^()（）【】\[\]]*[)）】\]]\s*$');

/// Brackets that name a different book of the series rather than another
/// translation of the title: "柳生忍法帖(第二部)", "沉默魔女的秘密（外传）".
final _partMarker = RegExp(
  r'外[传傳]|番外|短篇|[剧劇][场場]版|前[传傳]|[后後][传傳]|新[装裝]版|'
  r'第[0-9一二三四五六七八九十]{1,3}[部季]',
);

/// Drops a trailing parenthetical alias, as in wenku8's
/// "TIGER×DRAGON！(龙与虎)", which the other source leaves out. Brackets
/// that mark a sequel, side story or collection stay.
String stripAlias(String title) {
  final alias = _alias.firstMatch(title);
  if (alias == null || _partMarker.hasMatch(alias.group(0)!)) return title;
  final stripped = title.substring(0, alias.start);
  return stripped.trim().isEmpty ? title : stripped;
}

/// Keys that are equal for the same work across sources.
Future<List<String>> workKeys(List<String> titles) =>
    normalizeAll([for (final t in titles) stripAlias(t)]);

/// Bumped whenever [normalizeAll] or [stripAlias] changes, so stored keys
/// are recomputed once.
const catalogKeysVersion = 3;

/// Recomputes the normalized title, author and tag columns and the work
/// key of every book when they were made by an older version of the rules,
/// and fills in keys of books indexed before keys existed. Returns the
/// number of rows updated.
Future<int> refreshCatalogKeys(Database db) async {
  final stored = db.select(
    "SELECT value FROM kv WHERE key = 'catalog.keys_version'",
  );
  final current =
      stored.isNotEmpty && stored.first['value'] == '$catalogKeysVersion';
  final rows = db.select(
    'SELECT source, id, title, author, tags FROM books'
    '${current ? " WHERE work_key = ''" : ''}',
  );
  const batch = 500;
  for (var i = 0; i < rows.length; i += batch) {
    final part = rows.skip(i).take(batch).toList();
    final n = part.length;
    final norm = await normalizeAll([
      for (final r in part) r['title'] as String,
      for (final r in part) r['author'] as String,
      for (final r in part) r['tags'] as String,
    ]);
    final keys = await workKeys([for (final r in part) r['title'] as String]);
    db.execute('BEGIN');
    try {
      final stmt = db.prepare(
        'UPDATE books SET title_norm = ?, author_norm = ?, tags_norm = ?, '
        'work_key = ? WHERE source = ? AND id = ?',
      );
      try {
        for (var k = 0; k < n; k++) {
          stmt.execute([
            norm[k],
            norm[n + k],
            norm[2 * n + k],
            keys[k],
            part[k]['source'],
            part[k]['id'],
          ]);
        }
      } finally {
        stmt.close();
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
  db.execute(
    "INSERT OR REPLACE INTO kv (key, value) VALUES ('catalog.keys_version', ?)",
    ['$catalogKeysVersion'],
  );
  return rows.length;
}
