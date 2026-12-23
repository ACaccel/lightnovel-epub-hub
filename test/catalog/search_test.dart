import 'package:lightnovel_epub_hub/catalog/normalize.dart';
import 'package:lightnovel_epub_hub/catalog/search.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:test/test.dart';

void main() {
  test('normalizeAll', () async {
    final out = await normalizeAll(['在怪異管理局，當「文職」人員！', 'Re:ゼロ ～Ａｂｃ～', '  ・—']);
    expect(out[0], '在怪异管理局当文职人员');
    expect(out[1], 'reゼロabc');
    expect(out[2], '');
    // Japanese kanji forms meet their Chinese counterparts.
    expect(await normalizeAll(['平坂読', '平坂讀']), ['平坂读', '平坂读']);
    expect(await normalizeAll(['无限的 𝓲', '𝐁𝐨𝐥𝐝 𝟏𝟐', '𝚤']), [
      '无限的i',
      'bold12',
      'i',
    ]);
  });

  test('each source keeps its place among equally good results', () async {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    // bilinovel ranks by listing position, wenku8 by a large date value.
    for (final (source, id, rank) in [
      ('bilinovel', 1, 5),
      ('bilinovel', 2, 900),
      ('wenku8', 3, 79738790),
      ('wenku8', 4, 79900000),
    ]) {
      db.execute(
        'INSERT INTO books (source, id, title, title_norm, update_rank, '
        "indexed_at) VALUES (?, ?, '魔女', '魔女的书', ?, 'x')",
        [source, id, rank],
      );
    }
    expect([for (final b in searchBooks(db, '魔女')) b.id], [1, 3, 2, 4]);
  });

  test('search ranking', () async {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    final rows = [
      // id, title, author, tags, rank
      (1, '魔王學院', '甲', '奇幻', 5),
      (2, '學院魔王', '乙', '奇幻', 1),
      (3, '魔王', '丙', '奇幻', 9),
      (4, '別的書', '魔王作者', '奇幻', 0),
      (5, '另一本', '丁', '魔王 战斗', 0),
      (6, '前綴 魔王傳', '戊', '', 2),
      (7, '100%_書', '己', '', 3),
    ];
    final norms = await normalizeAll([
      for (final r in rows) ...[r.$2, r.$3, r.$4],
    ]);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      db.execute(
        'INSERT INTO books (source,id,title,title_norm,author,author_norm,'
        "tags,tags_norm,update_rank,indexed_at) VALUES ('bilinovel',?,?,?,?,?,?,?,?,?)",
        [
          r.$1,
          r.$2,
          norms[i * 3],
          r.$3,
          norms[i * 3 + 1],
          r.$4,
          norms[i * 3 + 2],
          r.$5,
          nowIso(),
        ],
      );
    }
    final q = (await normalizeAll(['魔王'])).single;
    final ids = [for (final b in searchBooks(db, q)) b.id];
    // The exact title first, then titles starting with the query, titles
    // containing it (in rank order), and last the author and tag matches.
    expect(ids, [3, 1, 2, 6, 4, 5]);
    expect(searchBooks(db, ''), isEmpty);
    expect(searchBooks(db, q, limit: 2), hasLength(2));
    expect(searchBooks(db, '%'), isEmpty);
    expect(searchBooks(db, '100'), hasLength(1));
    expect(searchBooks(db, '_'), isEmpty);
    expect(searchBooks(db, q).last.tags, ['魔王', '战斗']);
  });

  test('serial statuses of both sources read the same', () {
    expect(serialStatus('连载中'), '连载');
    expect(serialStatus('连载'), '连载');
    expect(serialStatus('已完结'), '完结');
    expect(serialStatus('完结'), '完结');
    expect(serialStatus('已动画化'), '已动画化');
    expect(serialStatus(''), '');
  });

  test('booksByRef keeps the requested order and skips unknown books', () {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    for (final (source, id, blocked) in [
      ('bilinovel', 1, 0),
      ('wenku8', 1, 1),
    ]) {
      db.execute(
        'INSERT INTO books (source, id, title, title_norm, tags, blocked, '
        "work_key, indexed_at) VALUES (?, ?, '书', '书', '奇幻 恋爱', ?, 'k', 'x')",
        [source, id, blocked],
      );
    }
    final rows = booksByRef(db, [
      (source: 'wenku8', id: 1),
      (source: 'wenku8', id: 99),
      (source: 'bilinovel', id: 1),
    ]);
    expect([for (final r in rows) r.source], ['wenku8', 'bilinovel']);
    expect(rows.first.blocked, isTrue);
    expect(rows.last.blocked, isFalse);
    expect(rows.first.tags, ['奇幻', '恋爱']);
    expect(rows.first.workKey, 'k');
    expect(rows.first.toJson(), {
      'source': 'wenku8',
      'id': 1,
      'workKey': 'k',
      'blocked': true,
      'title': '书',
      'author': '',
      'status': '',
      'tags': ['奇幻', '恋爱'],
      'words': '',
      'rating': '',
      'intro': '',
    });
    expect(booksByRef(db, const []), isEmpty);
  });
}
