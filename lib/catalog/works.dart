import 'package:sqlite3/sqlite3.dart';

import 'normalize.dart';
import 'work_key.dart';

/// A book in one source.
typedef BookRef = ({String source, int id});

/// How a cross-source match was found.
enum MatchKind { linked, workKey, authorTitle }

class WorkMatch {
  final BookRef book;
  final MatchKind kind;
  const WorkMatch(this.book, this.kind);
}

/// The same work in each other source, at most one per source.
///
/// Manual links win, then an identical work key, then the same author with
/// one title containing the other (catches suffixes such as "小说" and
/// aliases such as wenku8's "狼与香辛料(狼与辛香料)").
/// A manual unlink suppresses the automatic match for that source.
Map<String, WorkMatch> findMatches(Database db, String source, int id) {
  final self = db.select(
    'SELECT work_key, title_norm, author_norm FROM books '
    'WHERE source = ? AND id = ?',
    [source, id],
  );
  final result = <String, WorkMatch>{};
  final suppressed = <String>{};
  for (final r in db.select(
    'SELECT other_source, other_id, linked FROM work_links '
    'WHERE source = ? AND book_id = ? '
    'UNION ALL '
    'SELECT source, book_id, linked FROM work_links '
    'WHERE other_source = ? AND other_id = ?',
    [source, id, source, id],
  )) {
    final other = r['other_source'] as String;
    if (r['linked'] == 1) {
      result[other] = WorkMatch((
        source: other,
        id: r['other_id'] as int,
      ), MatchKind.linked);
    } else {
      suppressed.add(other);
    }
  }
  if (self.isEmpty) return result;
  final key = self.first['work_key'] as String;
  final title = self.first['title_norm'] as String;
  final author = self.first['author_norm'] as String;

  void consider(Iterable<Row> rows, MatchKind kind) {
    for (final r in rows) {
      final other = r['source'] as String;
      if (other == source ||
          result.containsKey(other) ||
          suppressed.contains(other)) {
        continue;
      }
      result[other] = WorkMatch((source: other, id: r['id'] as int), kind);
    }
  }

  if (key.isNotEmpty) {
    consider(
      db.select(
        'SELECT source, id FROM books WHERE work_key = ? AND source != ? '
        'ORDER BY (author_norm = ?) DESC, update_rank',
        [key, source, author],
      ),
      MatchKind.workKey,
    );
  }
  if (author.isNotEmpty && title.length >= 2) {
    consider(
      db.select(
        r'''
        SELECT source, id FROM books
        WHERE source != ?1 AND author_norm = ?2 AND length(title_norm) >= 2
          AND (instr(title_norm, ?3) > 0 OR instr(?3, title_norm) > 0)
        ORDER BY abs(length(title_norm) - length(?3)), update_rank
        ''',
        [source, author, title],
      ),
      MatchKind.authorTitle,
    );
  }
  return result;
}

/// Records a manual link (or, with [linked] false, a "not the same work").
void setWorkLink(Database db, BookRef a, BookRef b, {required bool linked}) {
  db.execute('BEGIN');
  try {
    db.execute(
      'DELETE FROM work_links WHERE (source = ? AND book_id = ? AND other_source = ?) '
      'OR (source = ? AND book_id = ? AND other_source = ?)',
      [a.source, a.id, b.source, b.source, b.id, a.source],
    );
    db.execute(
      'INSERT INTO work_links (source, book_id, other_source, other_id, linked) '
      'VALUES (?, ?, ?, ?, ?)',
      [a.source, a.id, b.source, b.id, linked ? 1 : 0],
    );
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

/// One row of the cross-source volume table: the same volume in each
/// source that has it, keyed by source.
class AlignedVolume {
  final String key;
  final Map<String, String> names;

  /// Paired by position because the names gave no match.
  final bool byPosition;
  const AlignedVolume(this.key, this.names, {this.byPosition = false});
}

/// Pairs volumes of the same work across sources.
///
/// [volumes] maps source to its volume names in site order; [titles] maps
/// source to the book title there, which volume names often start with.
/// Rows follow the order of [primary]; volumes only another source has are
/// appended in that source's order. When the names pair nothing between
/// two sources and both have the same number of volumes (上冊 / 第一卷 上),
/// they are paired in order and marked [AlignedVolume.byPosition].
Future<List<AlignedVolume>> alignVolumes({
  required String primary,
  required Map<String, List<String>> volumes,
  required Map<String, String> titles,
}) async {
  final keysBySource = <String, List<String>>{};
  for (final e in volumes.entries) {
    keysBySource[e.key] = await volumeKeys(titles[e.key] ?? '', e.value);
  }
  final rows = <AlignedVolume>[];
  // key -> row indices still waiting for a partner, per source
  final open = <String, List<int>>{};
  final order = [primary, ...volumes.keys.where((s) => s != primary)];
  for (final source in order) {
    final names = volumes[source] ?? const [];
    final keys = keysBySource[source] ?? const [];
    for (var i = 0; i < names.length; i++) {
      final key = keys[i];
      final waiting = open[key]?.where(
        (r) => !rows[r].names.containsKey(source),
      );
      if (waiting != null && waiting.isNotEmpty) {
        rows[waiting.first].names[source] = names[i];
        continue;
      }
      rows.add(AlignedVolume(key, {source: names[i]}));
      (open[key] ??= []).add(rows.length - 1);
    }
  }
  return _pairByPosition(rows, order);
}

List<AlignedVolume> _pairByPosition(
  List<AlignedVolume> rows,
  List<String> order,
) {
  var result = rows;
  final primary = order.first;
  for (final source in order.skip(1)) {
    final waiting = [
      for (final r in result)
        if (r.names.containsKey(primary) && !r.names.containsKey(source)) r,
    ];
    final alone = [
      for (final r in result)
        if (r.names.length == 1 && r.names.containsKey(source)) r,
    ];
    final anyMatch = result.any(
      (r) => r.names.containsKey(primary) && r.names.containsKey(source),
    );
    if (anyMatch || waiting.isEmpty || waiting.length != alone.length) {
      continue;
    }
    final partner = {
      for (var i = 0; i < waiting.length; i++) waiting[i]: alone[i],
    };
    result = [
      for (final r in result)
        if (partner[r] case final other?)
          AlignedVolume(r.key, {...r.names, ...other.names}, byPosition: true)
        else if (!alone.contains(r))
          r,
    ];
  }
  return result;
}

// Chinese numerals need 第 or a unit after them, so a name such as
// "一年后" is not taken for volume 1.
final _numberedVolume = [
  RegExp(r'^第([0-9]+|[零〇一二两三四五六七八九十百]+)'),
  RegExp(r'^([0-9]+)'),
  RegExp(r'^([零〇一二两三四五六七八九十百]+)(?:卷|集|部|册)'),
];

/// Comparison keys for volume names: `n` plus the number when the name
/// (after the book title) starts with a volume number in Arabic or Chinese
/// numerals, otherwise `t` plus the normalized text.
Future<List<String>> volumeKeys(String title, List<String> names) async {
  final normalized = await normalizeAll([stripAlias(title), title, ...names]);
  final prefixes = {normalized[0], normalized[1]}
    ..removeWhere((t) => t.isEmpty);
  return [
    for (final n in normalized.skip(2))
      () {
        var rest = n;
        for (final t in prefixes) {
          if (rest.startsWith(t) && rest.length > t.length) {
            rest = rest.substring(t.length);
            break;
          }
        }
        for (final re in _numberedVolume) {
          final m = re.firstMatch(rest);
          final number = m == null ? null : _parseNumber(m.group(1)!);
          if (number != null) return 'n$number';
        }
        // 上卷 and 上册 name the same thing.
        return 't${rest.replaceAll('卷', '册')}';
      }(),
  ];
}

const _digits = {
  '零': 0,
  '〇': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

/// Arabic digits or Chinese numerals up to 999.
int? _parseNumber(String s) {
  final arabic = int.tryParse(s);
  if (arabic != null) return arabic;
  var total = 0;
  var current = 0;
  for (final ch in s.split('')) {
    if (_digits[ch] case final d?) {
      current = d;
    } else if (ch == '十') {
      total += (current == 0 ? 1 : current) * 10;
      current = 0;
    } else if (ch == '百') {
      total += (current == 0 ? 1 : current) * 100;
      current = 0;
    } else {
      return null;
    }
  }
  return total + current;
}
