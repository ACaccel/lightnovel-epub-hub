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
  });

  test('search ranking', () async {
    final db = openMemoryDatabase();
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
    final ids = [for (final b in searchBooks(db, q)) b['id']];
    // exact(3), prefix by rank (1), substring by rank (2 rank1, 6 rank2),
    // wait: 學院魔王 -> 学院魔王 contains; 前綴魔王傳 contains.
    expect(ids, [3, 1, 2, 6, 4, 5]);
    expect(searchBooks(db, ''), isEmpty);
    expect(searchBooks(db, q, limit: 2), hasLength(2));
    expect(searchBooks(db, '%'), isEmpty);
    expect(searchBooks(db, '100'), hasLength(1));
    expect(searchBooks(db, '_'), isEmpty);
    expect(searchBooks(db, q).last['tags'], ['魔王', '战斗']);
  });
}
