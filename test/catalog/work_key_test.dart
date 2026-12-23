import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test(
    'workKeys drop the alias and fold script, width and punctuation',
    () async {
      final keys = await workKeys([
        'TIGER×DRAGON！(龙与虎)',
        'ＴＩＧＥＲ×DRAGON！',
        '狼與香辛料（狼與辛香料）',
        '狼与香辛料',
        '柳生忍法帖(第二部)',
        '柳生忍法帖',
      ]);
      expect(keys[0], keys[1]);
      expect(keys[2], keys[3]);
      // A sequel marker is part of the title, so these stay apart.
      expect(keys[4], isNot(keys[5]));
      expect(keys[2], '狼与香辛料');
    },
  );

  // Stored keys are recomputed only when catalogKeysVersion changes. If this
  // list needs editing, the rules changed: bump the version in the same commit.
  test('catalog keys match the rules of version 3', () async {
    expect(catalogKeysVersion, 3);
    expect(
      await workKeys([
        'TIGER×DRAGON！(龙与虎)',
        'ＴＩＧＥＲ×DRAGON！',
        '狼與香辛料（狼與辛香料）',
        '平坂読',
        '柳生忍法帖(第二部)',
        '𝓲 Ａｂｃ１２３',
        '【推荐】',
        '書 [Web版]',
      ]),
      [
        'tigerdragon',
        'tigerdragon',
        '狼与香辛料',
        '平坂读',
        '柳生忍法帖第二部',
        'iabc123',
        '推荐',
        '书',
      ],
    );
  });

  test('stripAlias drops a trailing parenthetical only', () {
    expect(stripAlias('TIGER×DRAGON！(龙与虎)'), 'TIGER×DRAGON！');
    expect(stripAlias('狼与香辛料(狼与辛香料)'), '狼与香辛料');
    // Sequels, side stories and collections are other books.
    expect(stripAlias('Re:从零开始（短篇集）'), 'Re:从零开始（短篇集）');
    expect(stripAlias('柳生忍法帖(第二部)'), '柳生忍法帖(第二部)');
    expect(stripAlias('沉默魔女的秘密（外传）'), '沉默魔女的秘密（外传）');
    expect(stripAlias('(全)'), '(全)');
    expect(stripAlias('文学少女'), '文学少女');
  });

  test('stripAlias keeps titles whose whole text is bracketed', () {
    expect(stripAlias('【推荐】'), '【推荐】');
    expect(stripAlias('书 (  )'), '书');
    expect(stripAlias('书[Web版]'), '书');
    expect(stripAlias('书（完全版）（新装版）'), '书（完全版）（新装版）');
  });

  group('refreshCatalogKeys', () {
    late Database db;
    setUp(() => db = openMemoryDatabase());
    tearDown(() => db.close());

    void add(String source, int id, String title, {String key = ''}) =>
        db.execute(
          'INSERT INTO books (source, id, title, title_norm, author, tags, '
          'work_key, indexed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          [source, id, title, 'old', '平坂読', '奇幻 恋爱', key, 'x'],
        );

    Row row(int id) =>
        db.select('SELECT * FROM books WHERE id = ?', [id]).single;

    test('fills every column when the rules version is new', () async {
      add('bilinovel', 1, '书（甲）');
      add('wenku8', 2, 'ＡＢＣ');
      expect(await refreshCatalogKeys(db), 2);
      expect(row(1)['work_key'], '书');
      expect(row(1)['title_norm'], '书甲');
      expect(row(1)['author_norm'], '平坂读');
      expect(row(1)['tags_norm'], '奇幻恋爱');
      expect(row(2)['work_key'], 'abc');
      expect(
        db
            .select("SELECT value FROM kv WHERE key = 'catalog.keys_version'")
            .single['value'],
        '$catalogKeysVersion',
      );
    });

    test('later runs only fill books that have no key yet', () async {
      add('bilinovel', 1, '书');
      await refreshCatalogKeys(db);
      add('wenku8', 2, '新书');
      db.execute("UPDATE books SET title_norm = 'kept' WHERE id = 1");
      expect(await refreshCatalogKeys(db), 1);
      expect(row(1)['title_norm'], 'kept');
      expect(row(2)['work_key'], '新书');
      expect(await refreshCatalogKeys(db), 0);
    });

    test('an older rules version recomputes everything', () async {
      add('bilinovel', 1, '书', key: 'stale');
      db.execute(
        "INSERT INTO kv (key, value) VALUES ('catalog.keys_version', '1')",
      );
      expect(await refreshCatalogKeys(db), 1);
      expect(row(1)['work_key'], '书');
    });

    test('an empty catalog only records the version', () async {
      expect(await refreshCatalogKeys(db), 0);
      expect(db.select('SELECT * FROM kv'), hasLength(1));
    });

    test('works across more than one batch', () async {
      db.execute('BEGIN');
      for (var i = 1; i <= 1100; i++) {
        add('bilinovel', i, '书$i');
      }
      db.execute('COMMIT');
      expect(await refreshCatalogKeys(db), 1100);
      expect(row(1100)['work_key'], '书1100');
      expect(
        db
            .select("SELECT COUNT(*) c FROM books WHERE work_key = ''")
            .single['c'],
        0,
      );
    });
  });
}
