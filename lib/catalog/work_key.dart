import 'package:sqlite3/sqlite3.dart';

import 'normalize.dart';

final _alias = RegExp(r'\s*[(（【\[][^()（）【】\[\]]*[)）】\]]\s*$');

/// Drops a trailing parenthetical alias, as in wenku8's
/// "TIGER×DRAGON！(龙与虎)", which the other source leaves out.
String stripAlias(String title) {
  final stripped = title.replaceFirst(_alias, '');
  return stripped.trim().isEmpty ? title : stripped;
}

/// Keys that are equal for the same work across sources.
Future<List<String>> workKeys(List<String> titles) =>
    normalizeAll([for (final t in titles) stripAlias(t)]);

/// Fills in work keys for books indexed before keys existed.
Future<int> backfillWorkKeys(Database db) async {
  final rows = db.select(
    "SELECT source, id, title FROM books WHERE work_key = ''",
  );
  if (rows.isEmpty) return 0;
  const batch = 500;
  for (var i = 0; i < rows.length; i += batch) {
    final part = rows.skip(i).take(batch).toList();
    final keys = await workKeys([for (final r in part) r['title'] as String]);
    db.execute('BEGIN');
    try {
      final stmt = db.prepare(
        'UPDATE books SET work_key = ? WHERE source = ? AND id = ?',
      );
      try {
        for (var k = 0; k < part.length; k++) {
          stmt.execute([keys[k], part[k]['source'], part[k]['id']]);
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
  return rows.length;
}
