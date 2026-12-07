import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/catalog/works.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('stripAlias drops a trailing parenthetical only', () {
    expect(stripAlias('TIGER×DRAGON！(龙与虎)'), 'TIGER×DRAGON！');
    expect(stripAlias('Re:从零开始（短篇集）'), 'Re:从零开始');
    expect(stripAlias('(全)'), '(全)');
    expect(stripAlias('文学少女'), '文学少女');
  });

  test(
    'volumeKeys reads numbers after the title in any numeral style',
    () async {
      expect(
        await volumeKeys('文学少女', [
          '文学少女 1 渴望死亡的小丑',
          '第一卷 渴望死亡的小丑',
          '第十二卷 群羊之宴（上）',
          '短篇集1 照常运转',
          '上卷',
          '一年后的故事',
        ]),
        ['n1', 'n1', 'n12', 't短篇集1照常运转', 't上册', 't一年后的故事'],
      );
    },
  );

  test(
    'alignVolumes pairs by key and appends volumes only others have',
    () async {
      final rows = await alignVolumes(
        primary: 'bilinovel',
        volumes: {
          'bilinovel': ['书 1', '书 2', '书 外传'],
          'wenku8': ['第二卷', '第一卷', '第三卷'],
        },
        titles: {'bilinovel': '书', 'wenku8': '书'},
      );
      expect(
        [for (final r in rows) r.names],
        [
          {'bilinovel': '书 1', 'wenku8': '第一卷'},
          {'bilinovel': '书 2', 'wenku8': '第二卷'},
          {'bilinovel': '书 外传'},
          {'wenku8': '第三卷'},
        ],
      );
    },
  );

  test('alignVolumes pairs by position when names never match', () async {
    final rows = await alignVolumes(
      primary: 'bilinovel',
      volumes: {
        'bilinovel': ['来自新世界 上册', '来自新世界 下册'],
        'wenku8': ['第一卷 上', '第二卷 下'],
      },
      titles: {'bilinovel': '来自新世界', 'wenku8': '来自新世界'},
    );
    expect(
      [for (final r in rows) r.names],
      [
        {'bilinovel': '来自新世界 上册', 'wenku8': '第一卷 上'},
        {'bilinovel': '来自新世界 下册', 'wenku8': '第二卷 下'},
      ],
    );
    expect(rows.every((r) => r.byPosition), isTrue);
  });

  group('findMatches', () {
    late Database db;
    setUp(() => db = openMemoryDatabase());
    tearDown(() => db.close());

    void book(String source, int id, String title, String author) => db.execute(
      'INSERT INTO books (source, id, title, title_norm, author, '
      "author_norm, work_key, indexed_at) VALUES (?, ?, ?, ?, ?, ?, ?, 'x')",
      [source, id, title, title, author, author, stripAlias(title)],
    );

    test('by work key, then author with a title prefix', () {
      book('bilinovel', 1, '龙与虎', '竹宫ゆゆこ');
      book('wenku8', 2, '龙与虎(TIGER)', '竹宫ゆゆこ');
      book('bilinovel', 3, '魔法使之夜', '奈须蘑菇');
      book('wenku8', 4, '魔法使之夜小说', '奈须蘑菇');
      book('bilinovel', 5, '狼与辛香料', '支仓冻砂');
      book('wenku8', 6, '狼与香辛料狼与辛香料', '支仓冻砂');
      expect(findMatches(db, 'bilinovel', 1)['wenku8']!.book.id, 2);
      expect(
        findMatches(db, 'bilinovel', 1)['wenku8']!.kind,
        MatchKind.workKey,
      );
      expect(
        findMatches(db, 'wenku8', 4)['bilinovel']!.kind,
        MatchKind.authorTitle,
      );
    });

    test('manual links override and unlinks suppress', () {
      book('bilinovel', 1, '甲', '作者');
      book('wenku8', 2, '甲', '作者');
      book('wenku8', 9, '别名', '别人');
      setWorkLink(
        db,
        (source: 'wenku8', id: 2),
        (source: 'bilinovel', id: 1),
        linked: false,
      );
      expect(findMatches(db, 'bilinovel', 1), isEmpty);
      setWorkLink(
        db,
        (source: 'bilinovel', id: 1),
        (source: 'wenku8', id: 9),
        linked: true,
      );
      final m = findMatches(db, 'bilinovel', 1)['wenku8']!;
      expect((m.book.id, m.kind), (9, MatchKind.linked));
      // Seen from the other side too.
      expect(findMatches(db, 'wenku8', 9)['bilinovel']!.book.id, 1);
    });
  });
}
