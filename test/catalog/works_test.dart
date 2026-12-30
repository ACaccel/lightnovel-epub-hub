import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/catalog/works.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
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

  test('alignVolumes reads Ep numbers and pairs names that contain '
      'each other', () async {
    final rows = await alignVolumes(
      primary: 'bilinovel',
      volumes: {
        'bilinovel': [
          '86 Ep.1',
          '86 Ep.2 Run through the battlefront（上）',
          '86 短篇',
          '86 Alter.1 ─死神偶尔挥洒青春─',
        ],
        'wenku8': [
          '第一卷',
          '第二卷 -Run through the battlefront-上',
          '短篇集 Alter.1 死神偶尔挥洒青春',
          '短篇集2',
        ],
      },
      titles: {'bilinovel': '86', 'wenku8': '86(Eighty Six)'},
    );
    expect(
      [for (final r in rows) r.names],
      [
        {'bilinovel': '86 Ep.1', 'wenku8': '第一卷'},
        {
          'bilinovel': '86 Ep.2 Run through the battlefront（上）',
          'wenku8': '第二卷 -Run through the battlefront-上',
        },
        {'bilinovel': '86 短篇'},
        {
          'bilinovel': '86 Alter.1 ─死神偶尔挥洒青春─',
          'wenku8': '短篇集 Alter.1 死神偶尔挥洒青春',
        },
        {'wenku8': '短篇集2'},
      ],
    );
    expect(rows.any((r) => r.byPosition), isFalse);
  });

  test('alignVolumes keeps row keys unique and pairs names that differ '
      'only in digits', () async {
    final rows = await alignVolumes(
      primary: 'bilinovel',
      volumes: {
        'bilinovel': ['书 15', '书 短篇集1 照常运转', '书 短篇集2 见闻录'],
        'wenku8': ['第十五卷', '15卷会展限定短篇集 特别插话', '短篇集 照常运转'],
      },
      titles: {'bilinovel': '书', 'wenku8': '书'},
    );
    expect(
      [for (final r in rows) r.names],
      [
        {'bilinovel': '书 15', 'wenku8': '第十五卷'},
        {'bilinovel': '书 短篇集1 照常运转', 'wenku8': '短篇集 照常运转'},
        {'bilinovel': '书 短篇集2 见闻录'},
        {'wenku8': '15卷会展限定短篇集 特别插话'},
      ],
    );
    expect(rows.map((r) => r.key).toSet(), hasLength(rows.length));
  });

  test('alignVolumes follows manual links over every rule', () async {
    final rows = await alignVolumes(
      primary: 'bilinovel',
      volumes: {
        'bilinovel': ['书 1', '书 2', '书 外传'],
        'wenku8': ['第一卷', '第二卷', '番外'],
      },
      titles: {'bilinovel': '书', 'wenku8': '书'},
      links: [
        (
          a: (source: 'bilinovel', name: '书 外传'),
          b: (source: 'wenku8', name: '番外'),
          linked: true,
        ),
        (
          a: (source: 'bilinovel', name: '书 2'),
          b: (source: 'wenku8', name: '第二卷'),
          linked: false,
        ),
        // A link to a volume the site no longer lists is ignored.
        (
          a: (source: 'bilinovel', name: '书 1'),
          b: (source: 'wenku8', name: '旧名'),
          linked: true,
        ),
      ],
    );
    expect(
      [for (final r in rows) r.names],
      [
        {'bilinovel': '书 1', 'wenku8': '第一卷'},
        {'bilinovel': '书 2'},
        {'bilinovel': '书 外传', 'wenku8': '番外'},
        {'wenku8': '第二卷'},
      ],
    );
    expect([for (final r in rows) r.manual], [false, false, true, false]);
  });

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

  test(
    'alignVolumes pairs leftovers by position next to a subtitle pair',
    () async {
      final rows = await alignVolumes(
        primary: 'bilinovel',
        volumes: {
          'bilinovel': ['超人计划 全一册', '超人计划 infinity'],
          'wenku8': ['第一卷', '第二卷 超人计划infinity'],
        },
        titles: {'bilinovel': '超人计划', 'wenku8': '超人计划'},
      );
      expect(
        [for (final r in rows) r.names],
        [
          {'bilinovel': '超人计划 全一册', 'wenku8': '第一卷'},
          {'bilinovel': '超人计划 infinity', 'wenku8': '第二卷 超人计划infinity'},
        ],
      );
      expect([for (final r in rows) r.byPosition], [true, false]);
    },
  );

  test(
    'alignVolumes pairs by subtitle when the sources number apart',
    () async {
      // bilinovel numbers the short story collections with the main volumes;
      // wenku8 numbers them apart.
      final rows = await alignVolumes(
        primary: 'bilinovel',
        volumes: {
          'bilinovel': [
            '惊爆危机 1 当战斗的男孩对上女孩',
            '惊爆危机 2 管不住的一匹狼？',
            '惊爆危机 3 失控的One-night stand',
            '惊爆危机 4 提不起劲的二出局满垒？',
            '惊爆危机 6 动荡的Into the blue',
            '惊爆危机 8 结束的Day by day（上）',
            '惊爆危机 9 结束的Day by day（下）',
          ],
          'wenku8': [
            '第一卷 战斗的boy meets girl',
            '第二卷 失控的One night stand',
            '第三卷 动荡的INTO THE BLUE',
            '第四卷 终结的day by day(上)',
            '第五卷 终结的day by day(下)',
            '短篇一 无法置之不理的一匹狼',
            '短篇二 提不起劲的二出局满垒',
          ],
        },
        titles: {'bilinovel': '惊爆危机', 'wenku8': '全金属狂潮(惊爆危机)'},
      );
      expect(
        [for (final r in rows) r.names],
        [
          {'bilinovel': '惊爆危机 1 当战斗的男孩对上女孩'},
          {'bilinovel': '惊爆危机 2 管不住的一匹狼？'},
          {
            'bilinovel': '惊爆危机 3 失控的One-night stand',
            'wenku8': '第二卷 失控的One night stand',
          },
          {'bilinovel': '惊爆危机 4 提不起劲的二出局满垒？', 'wenku8': '短篇二 提不起劲的二出局满垒'},
          {
            'bilinovel': '惊爆危机 6 动荡的Into the blue',
            'wenku8': '第三卷 动荡的INTO THE BLUE',
          },
          {
            'bilinovel': '惊爆危机 8 结束的Day by day（上）',
            'wenku8': '第四卷 终结的day by day(上)',
          },
          {
            'bilinovel': '惊爆危机 9 结束的Day by day（下）',
            'wenku8': '第五卷 终结的day by day(下)',
          },
          {'wenku8': '第一卷 战斗的boy meets girl'},
          {'wenku8': '短篇一 无法置之不理的一匹狼'},
        ],
      );
    },
  );

  test('alignVolumes leaves ambiguous subtitle matches alone', () async {
    Future<List<int>> sizes(List<String> b, List<String> w) async => [
      for (final r in await alignVolumes(
        primary: 'bilinovel',
        volumes: {'bilinovel': b, 'wenku8': w},
        titles: {'bilinovel': '书', 'wenku8': '书'},
      ))
        r.names.length,
    ];
    // The wenku8 subtitle fits both bilinovel ones equally well.
    expect(await sizes(['书 外传：海边的夏日约定', '书 外传：山边的夏日约定'], ['番外：林边的夏日约定']), [
      1,
      1,
      1,
    ]);
    // A label that two volumes of one source start with numbers nothing.
    expect(await sizes(['书 AB1 海边', '书 AB1 山顶'], ['AB1 森林的小屋']), [1, 1, 1]);
  });

  test('alignVolumes pairs volumes that share a label such as SS2', () async {
    final rows = await alignVolumes(
      primary: 'bilinovel',
      volumes: {
        'bilinovel': ['科学超电磁炮 SS2 俄罗斯能力实演篇', '科学超电磁炮 SS3 史迪特拉第瓦里篇'],
        'wenku8': ['SS2 能力实演旅行篇', 'SS3 斯塔蒂瓦里篇'],
      },
      titles: {'bilinovel': '科学超电磁炮', 'wenku8': '某科学的超电磁炮(科学超电磁炮)'},
    );
    expect(
      [for (final r in rows) r.names],
      [
        {'bilinovel': '科学超电磁炮 SS2 俄罗斯能力实演篇', 'wenku8': 'SS2 能力实演旅行篇'},
        {'bilinovel': '科学超电磁炮 SS3 史迪特拉第瓦里篇', 'wenku8': 'SS3 斯塔蒂瓦里篇'},
      ],
    );
    expect(rows.any((r) => r.byPosition), isFalse);
  });

  test(
    'alignVolumes trusts numbers over a lone subtitle that disagrees',
    () async {
      final rows = await alignVolumes(
        primary: 'bilinovel',
        volumes: {
          'bilinovel': ['书 1 开始的故事', '书 2 夏天的约定', '书 3 雪国的列车'],
          'wenku8': ['第一卷 开始的故事', '第二卷 海边的车站', '第三卷 夏天的约定'],
        },
        titles: {'bilinovel': '书', 'wenku8': '书'},
      );
      expect(
        [for (final r in rows) r.names],
        [
          {'bilinovel': '书 1 开始的故事', 'wenku8': '第一卷 开始的故事'},
          {'bilinovel': '书 2 夏天的约定', 'wenku8': '第二卷 海边的车站'},
          {'bilinovel': '书 3 雪国的列车', 'wenku8': '第三卷 夏天的约定'},
        ],
      );
    },
  );

  test('volume links replace earlier ones and clear per work', () {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    const books = {'bilinovel': 1, 'wenku8': 2};
    BookVolume b(String name) => (source: 'bilinovel', id: 1, name: name);
    BookVolume w(String name) => (source: 'wenku8', id: 2, name: name);
    setVolumeLink(db, w('番外'), b('外传'), linked: true);
    setVolumeLink(db, b('外传'), w('短篇'), linked: true);
    setVolumeLink(db, b('2'), w('第二卷'), linked: false);
    expect(loadVolumeLinks(db, books), [
      (
        a: (source: 'bilinovel', name: '外传'),
        b: (source: 'wenku8', name: '短篇'),
        linked: true,
      ),
      (
        a: (source: 'bilinovel', name: '2'),
        b: (source: 'wenku8', name: '第二卷'),
        linked: false,
      ),
    ]);
    expect(loadVolumeLinks(db, {'bilinovel': 1, 'wenku8': 3}), isEmpty);
    expect(clearVolumeLinks(db, books), 2);
    expect(loadVolumeLinks(db, books), isEmpty);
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

    test('a match must be the best one seen from both sides', () {
      // Same key; the namesake by another author belongs to its own twin.
      book('wenku8', 10, '花物语(物语系列六)', '西尾维新');
      book('wenku8', 11, '花物语', '吉屋信子');
      book('bilinovel', 12, '花物语', '吉屋信子');
      expect(findMatches(db, 'bilinovel', 12)['wenku8']!.book.id, 11);
      expect(findMatches(db, 'wenku8', 11)['bilinovel']!.book.id, 12);
      expect(findMatches(db, 'wenku8', 10), isEmpty);

      // Containment: the side story is not the main series.
      book('bilinovel', 20, '眷族编年史', '大森藤野');
      book('wenku8', 21, '眷族编年史', '大森藤野');
      book('wenku8', 22, '眷族编年史外传剑姬神圣谭', '大森藤野');
      expect(findMatches(db, 'wenku8', 22), isEmpty);
      expect(findMatches(db, 'bilinovel', 20)['wenku8']!.book.id, 21);
    });

    test('a web version the source lists apart is its own work', () {
      book('bilinovel', 30, '黑之召唤士', '迷井豆腐');
      book('bilinovel', 31, '黑之召唤士 (Web)', '迷井豆腐');
      book('wenku8', 32, '黑之召唤士(Black Summoner)', '迷井豆腐');
      expect(findMatches(db, 'wenku8', 32)['bilinovel']!.book.id, 30);
      expect(findMatches(db, 'bilinovel', 30)['wenku8']!.book.id, 32);
      expect(findMatches(db, 'bilinovel', 31), isEmpty);

      // Without a separate 文庫 book, the web one is the work there.
      book('bilinovel', 40, '佣兵与小说家 (web)', '南');
      book('wenku8', 41, '佣兵与小说家', '南');
      expect(findMatches(db, 'wenku8', 41)['bilinovel']!.book.id, 40);
    });

    test('a book the source files as a web novel loses to its 文庫 twin', () {
      // Same title; the web one was updated more recently.
      book('bilinovel', 50, '转生贵族的异世界冒险录', '夜州');
      book('bilinovel', 51, '转生贵族的异世界冒险录', '夜州');
      book('wenku8', 52, '转生贵族的异世界冒险录', '夜州');
      db.execute('UPDATE books SET update_rank = id');
      db.execute("UPDATE books SET web = 1 WHERE id = 50");
      expect(findMatches(db, 'wenku8', 52)['bilinovel']!.book.id, 51);
      expect(findMatches(db, 'bilinovel', 51)['wenku8']!.book.id, 52);
      expect(findMatches(db, 'bilinovel', 50), isEmpty);

      // Containment matching follows the same rule.
      book('bilinovel', 60, '某魔法师的故事', '甲');
      book('bilinovel', 61, '某魔法师的故事', '甲');
      book('wenku8', 62, '某魔法师的故事小说', '甲');
      db.execute('UPDATE books SET update_rank = id');
      db.execute("UPDATE books SET web = 1 WHERE id = 60");
      expect(findMatches(db, 'wenku8', 62)['bilinovel']!.book.id, 61);

      // A web novel that is the source's only book of the work still matches.
      book('bilinovel', 70, '只有网络版', '乙');
      book('wenku8', 71, '只有网络版', '乙');
      db.execute("UPDATE books SET web = 1 WHERE id = 70");
      expect(findMatches(db, 'wenku8', 71)['bilinovel']!.book.id, 70);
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

    test('a manually linked book takes no automatic match', () {
      book('bilinovel', 1, '甲', '作者');
      book('wenku8', 2, '甲', '作者');
      book('bilinovel', 3, '别名', '别人');
      setWorkLink(
        db,
        (source: 'wenku8', id: 2),
        (source: 'bilinovel', id: 3),
        linked: true,
      );
      expect(findMatches(db, 'bilinovel', 1), isEmpty);
      expect(findMatches(db, 'wenku8', 2)['bilinovel']!.book.id, 3);
      expect(findMatches(db, 'bilinovel', 3)['wenku8']!.book.id, 2);
    });

    test('an unlink toward a source holds for all of its books', () {
      book('bilinovel', 1, '甲', '作者');
      book('bilinovel', 9, '别名', '别人');
      book('wenku8', 2, '甲', '作者');
      setWorkLink(
        db,
        (source: 'wenku8', id: 2),
        (source: 'bilinovel', id: 9),
        linked: false,
      );
      expect(findMatches(db, 'bilinovel', 1), isEmpty);
      expect(findMatches(db, 'wenku8', 2), isEmpty);
    });

    test('a book paired by work key is not matched by author too', () {
      book('wenku8', 2, '魔法之夜', '甲');
      book('bilinovel', 1, '魔法之夜小说', '甲');
      book('bilinovel', 3, '魔法之夜', '乙');
      expect(findMatches(db, 'wenku8', 2)['bilinovel']!.book.id, 3);
      expect(findMatches(db, 'bilinovel', 3)['wenku8']!.book.id, 2);
      expect(findMatches(db, 'bilinovel', 1), isEmpty);
    });
  });
}
