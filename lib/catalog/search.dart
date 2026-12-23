import 'package:sqlite3/sqlite3.dart';

import '../db.dart';

/// A catalog book as search shows it.
class CatalogBook {
  final String source;
  final int id;
  final String workKey;
  final bool blocked;
  final String title;
  final String author;

  /// [serialStatus] of the site's wording.
  final String status;
  final List<String> tags;
  final String words;
  final String rating;
  final String intro;

  const CatalogBook({
    required this.source,
    required this.id,
    required this.workKey,
    required this.blocked,
    required this.title,
    required this.author,
    required this.status,
    required this.tags,
    required this.words,
    required this.rating,
    required this.intro,
  });

  factory CatalogBook._fromRow(Row r) => CatalogBook(
    source: r['source'] as String,
    id: r['id'] as int,
    workKey: r['work_key'] as String,
    blocked: r['blocked'] == 1,
    title: r['title'] as String,
    author: r['author'] as String,
    status: serialStatus(r['status'] as String),
    tags: (r['tags'] as String).split(' ').where((t) => t.isNotEmpty).toList(),
    words: r['words'] as String,
    rating: r['rating'] as String,
    intro: r['intro'] as String,
  );

  Map<String, Object?> toJson() => {
    'source': source,
    'id': id,
    'workKey': workKey,
    'blocked': blocked,
    'title': title,
    'author': author,
    'status': status,
    'tags': tags,
    'words': words,
    'rating': rating,
    'intro': intro,
  };
}

/// Searches every source's catalog with an already normalized query (see
/// normalizeAll). Rows of one work in several sources are not merged here.
///
/// Tiers: exact title, title prefix, title substring, author, tags. Ties are
/// broken by recency within the row's own source: sources rank updates on
/// different scales (a listing position, a date), so the rank is compared
/// as a percentile, and neither source crowds out the other.
List<CatalogBook> searchBooks(
  Database db,
  String normalizedQuery, {
  int limit = 50,
}) {
  if (normalizedQuery.isEmpty) return const [];
  final like = escapeLike(normalizedQuery);
  final rows = db.select(
    r'''
    SELECT * FROM (
      SELECT source, id, title, author, tags, status, words, rating, intro,
        work_key, blocked,
        percent_rank() OVER (PARTITION BY source ORDER BY update_rank)
          AS recency,
        CASE
          WHEN title_norm = ?1 THEN 0
          WHEN title_norm LIKE ?2 || '%' ESCAPE '\' THEN 1
          WHEN title_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 2
          WHEN author_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 3
          WHEN tags_norm LIKE '%' || ?2 || '%' ESCAPE '\' THEN 4
        END AS tier FROM books
    ) WHERE tier IS NOT NULL
    ORDER BY tier, recency, source, id
    LIMIT ?3
    ''',
    [normalizedQuery, like, limit],
  );
  return [for (final r in rows) CatalogBook._fromRow(r)];
}

/// The search fields of the given books, in the given order; unknown books
/// are left out.
List<CatalogBook> booksByRef(
  Database db,
  Iterable<({String source, int id})> refs,
) => [
  for (final ref in refs)
    for (final r in db.select(
      'SELECT source, id, title, author, tags, status, words, rating, intro, '
      'work_key, blocked FROM books WHERE source = ? AND id = ?',
      [ref.source, ref.id],
    ))
      CatalogBook._fromRow(r),
];

/// Maps the sources' wordings of a serialization status to one pair, so
/// that 「连载中」 (wenku8) and 「连载」 (bilinovel) read and look the same.
/// Other values, such as 「已动画化」, are returned unchanged.
String serialStatus(String status) => switch (status.trim()) {
  '连载' || '连载中' || '連載' || '連載中' => '连载',
  '完结' || '已完结' || '完結' || '已完結' || '已完成' => '完结',
  final s => s,
};
