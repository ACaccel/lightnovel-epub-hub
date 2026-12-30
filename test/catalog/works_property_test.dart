import 'dart:math';

import 'package:lightnovel_epub_hub/catalog/book_ref.dart';
import 'package:lightnovel_epub_hub/catalog/normalize.dart';
import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/catalog/works.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _sources = ['bilinovel', 'wenku8'];
const _titles = [
  'X',
  'X(web)',
  'XY',
  'XY (Web)',
  'XYZ',
  'XY外传',
  'XY(第二部)',
  '柳生忍法帖',
  '柳生忍法帖(第二部)',
  '狼与香辛料',
  '狼与香辛料(狼与辛香料)',
  '狼与香辛料小说',
  '香辛料',
  '花物语',
  '花物语(web版)',
  '物语',
];
const _authors = ['', '甲', '乙', '丙'];
const _seeds = 200;

/// A link or unlink of one book of each source.
typedef _Link = ({int a, int b, bool linked});

void main() {
  late List<String> titleNorms;
  late List<String> keys;
  late List<String> authorNorms;
  setUpAll(() async {
    titleNorms = await normalizeAll(_titles);
    keys = await workKeys(_titles);
    authorNorms = await normalizeAll(_authors);
  });

  /// Fills [db] with 2 to 8 books of each source and returns their counts.
  List<int> fill(Database db, Random random) {
    // A few titles and authors per catalog, so that books collide often.
    final titles = [
      for (var i = 0; i < 2 + random.nextInt(4); i++)
        random.nextInt(_titles.length),
    ];
    final authors = [
      for (var i = 0; i < 1 + random.nextInt(2); i++)
        random.nextInt(_authors.length),
    ];
    return [
      for (final source in _sources)
        () {
          final n = 2 + random.nextInt(7);
          for (var id = 1; id <= n; id++) {
            final t = titles[random.nextInt(titles.length)];
            final a = authors[random.nextInt(authors.length)];
            db.execute(
              'INSERT INTO books (source, id, title, title_norm, author, '
              'author_norm, work_key, web, update_rank, indexed_at) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
              [
                source,
                id,
                _titles[t],
                titleNorms[t],
                _authors[a],
                authorNorms[a],
                keys[t],
                random.nextInt(4) == 0 ? 1 : 0,
                random.nextInt(5),
                nowIso(),
              ],
            );
          }
          return n;
        }(),
    ];
  }

  void link(Database db, Random random, _Link l) {
    final BookRef a = (source: _sources[0], id: l.a);
    final BookRef b = (source: _sources[1], id: l.b);
    // The page of either book may have been the one it was made on.
    random.nextBool()
        ? setWorkLink(db, a, b, linked: l.linked)
        : setWorkLink(db, b, a, linked: l.linked);
  }

  /// Checks every book of the catalog against the manual links in force
  /// ([linked]) and the pairs declared not the same work ([apart]).
  List<String> check(
    Database db,
    List<int> counts,
    Set<(int, int)> linked,
    Set<(int, int)> apart,
  ) {
    final broken = <String>[];
    final matches = [
      for (var s = 0; s < 2; s++)
        {
          for (var id = 1; id <= counts[s]; id++)
            id: findMatches(db, _sources[s], id)[_sources[1 - s]],
        },
    ];
    String name(int s, int id) => '${_sources[s]}:$id';
    for (var s = 0; s < 2; s++) {
      final taken = <int, int>{};
      for (final MapEntry(key: id, value: match) in matches[s].entries) {
        if (match == null) continue;
        final other = match.book.id;
        expect(match.book.source, _sources[1 - s]);
        final back = matches[1 - s][other]?.book.id;
        if (back != id) {
          broken.add(
            '${name(s, id)} matches ${name(1 - s, other)} '
            '(${match.kind.name}), which matches ${back ?? 'nothing'}',
          );
        }
        if (taken[other] case final first?) {
          broken.add(
            '${name(1 - s, other)} is the partner of both '
            '${name(s, first)} and ${name(s, id)}',
          );
        }
        taken[other] = id;
      }
    }
    for (final (a, b) in linked) {
      if (matches[0][a]?.book.id != b || matches[1][b]?.book.id != a) {
        broken.add('manual link $a-$b is not returned for both sides');
      }
    }
    for (final (a, b) in apart) {
      if (matches[0][a]?.book.id == b || matches[1][b]?.book.id == a) {
        broken.add('unlinked pair $a-$b is matched');
      }
    }
    return broken;
  }

  /// Runs every seed. With [relink], a book may get several links and
  /// unlinks one after another; otherwise each is in one at most.
  List<String> run({required bool relink}) {
    final broken = <String>[];
    for (var seed = 0; seed < _seeds; seed++) {
      final random = Random(seed);
      final db = openMemoryDatabase();
      addTearDown(db.close);
      final counts = fill(db, random);
      final linked = <(int, int)>{};
      final apart = <(int, int)>{};
      final used = [<int>{}, <int>{}];
      final log = <String>[];
      for (var i = random.nextInt(relink ? 8 : 4); i > 0; i--) {
        final l = (
          a: 1 + random.nextInt(counts[0]),
          b: 1 + random.nextInt(counts[1]),
          linked: random.nextInt(3) != 0,
        );
        if (!relink) {
          if (used[0].contains(l.a) || used[1].contains(l.b)) continue;
          used[0].add(l.a);
          used[1].add(l.b);
        }
        link(db, random, l);
        log.add('${l.linked ? 'link' : 'unlink'} ${l.a}-${l.b}');
        // A link is in force until either book is linked or unlinked again:
        // an unlink may take the earlier link's place.
        linked.removeWhere((p) => p.$1 == l.a || p.$2 == l.b);
        apart.remove((l.a, l.b));
        (l.linked ? linked : apart).add((l.a, l.b));
      }
      for (final b in check(db, counts, linked, apart)) {
        broken.add('seed $seed [${log.join(', ')}]: $b');
      }
    }
    return broken;
  }

  test('matches are symmetric and one to one ($_seeds catalogs)', () {
    expect(run(relink: false), isEmpty);
  });

  test(
    'matches stay symmetric after books are linked again ($_seeds catalogs)',
    () => expect(run(relink: true), isEmpty),
  );

  test('linking a second book to a partner replaces the first link', () {
    final db = openMemoryDatabase();
    addTearDown(db.close);
    const a = (source: 'bilinovel', id: 1);
    const c = (source: 'wenku8', id: 1);
    const d = (source: 'wenku8', id: 2);
    // Both links made from the wenku8 pages.
    setWorkLink(db, c, a, linked: true);
    setWorkLink(db, d, a, linked: true);
    expect(findMatches(db, a.source, a.id)['wenku8']?.book, d);
    expect(findMatches(db, c.source, c.id)['bilinovel'], isNull);
  });
}
