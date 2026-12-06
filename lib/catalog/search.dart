import 'package:sqlite3/sqlite3.dart';

String _escapeLike(String s) =>
    s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

/// Searches the catalog with an already normalized query (see normalizeAll).
///
/// Tiers: exact title, title prefix, title substring, author, tags; ties are
/// broken by most recently updated first.
List<Map<String, Object?>> searchBooks(
  Database db,
  String normalizedQuery, {
  int limit = 50,
}) {
  if (normalizedQuery.isEmpty) return const [];
  final like = _escapeLike(normalizedQuery);
  final rows = db.select(
    r'''
    SELECT id, title, author, tags, status, words, rating, intro, tier FROM (
      SELECT *, CASE
        WHEN title_norm = ?1 THEN 0
        WHEN title_norm LIKE ?2 || '%' ESCAPE '\' THEN 1
        WHEN title_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 2
        WHEN author_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 3
        WHEN tags_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 4
      END AS tier FROM books
    ) WHERE tier IS NOT NULL
    ORDER BY tier, update_rank, id
    LIMIT ?3
    ''',
    [normalizedQuery, like, limit],
  );
  return [
    for (final r in rows)
      {
        'id': r['id'],
        'title': r['title'],
        'author': r['author'],
        'status': r['status'],
        'tags': (r['tags'] as String)
            .split(' ')
            .where((t) => t.isNotEmpty)
            .toList(),
        'words': r['words'],
        'rating': r['rating'],
        'intro': r['intro'],
      },
  ];
}
