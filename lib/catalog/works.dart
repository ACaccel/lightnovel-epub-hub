import 'package:sqlite3/sqlite3.dart';

import 'book_ref.dart';
import 'normalize.dart';
import 'work_key.dart';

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
/// aliases such as wenku8's "狼与香辛料(狼与辛香料)"). Candidates are tried
/// best first (identical title, plain title, same author); an automatic
/// match also needs this book to be the candidate's own best match among its
/// source's books, so a sequel or a namesake by another author is not taken
/// for the work ("柳生忍法帖" vs "柳生忍法帖(第二部)", two different
/// "花物语"). When a source lists a web version as a book of its own next to
/// the 文庫 one ("黑之召唤士 (Web)", or a book the source files as a web
/// novel; see the `web` column), only the 文庫 one matches; a web
/// version that is the source's only book of the work still matches.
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
  final book = (
    source: source,
    id: id,
    key: self.first['work_key'] as String,
    title: self.first['title_norm'] as String,
    author: self.first['author_norm'] as String,
  );
  final others = db.select(
    'SELECT DISTINCT source FROM books WHERE source != ? ORDER BY source',
    [source],
  );
  for (final r in others) {
    final other = r['source'] as String;
    if (result.containsKey(other) || suppressed.contains(other)) continue;
    if (_keyPartner(db, book, other) case final partner?) {
      result[other] = WorkMatch((
        source: other,
        id: partner.id,
      ), MatchKind.workKey);
    } else if (_authorPartner(db, book, other) case final partner?) {
      result[other] = WorkMatch((
        source: other,
        id: partner.id,
      ), MatchKind.authorTitle);
    }
  }
  return result;
}

// Automatic matching is symmetric by construction: in each of its two
// steps, two books match only when each is the other's first candidate
// among the books that step may still pair. A book with a manual link or
// unlink toward the other source is out of both steps, and a book the work
// key pairs is out of the author step, for whichever side asks.

typedef _Book = ({
  String source,
  int id,
  String key,
  String title,
  String author,
});

_Book _bookOf(Row r) => (
  source: r['source'] as String,
  id: r['id'] as int,
  key: r['work_key'] as String,
  title: r['title_norm'] as String,
  author: r['author_norm'] as String,
);

const _columns = 'source, id, work_key, title_norm, author_norm';

/// Whether a manual link or unlink ties the book to a book of [other].
bool _manual(Database db, _Book book, String other) => db.select(
  'SELECT 1 FROM work_links WHERE '
  '(source = ?1 AND book_id = ?2 AND other_source = ?3) OR '
  '(other_source = ?1 AND other_id = ?2 AND source = ?3) LIMIT 1',
  [book.source, book.id, other],
).isNotEmpty;

/// The best candidate for [book] among the books of [other] with its work
/// key: a book the source files as a web novel last, then identical title,
/// then a plain title (nothing beyond the key, so "X(web)" ranks below "X"
/// of the same source), then same author.
_Book? _keyCandidate(Database db, _Book book, String other) {
  if (book.key.isEmpty) return null;
  for (final r in db.select(
    'SELECT $_columns FROM books WHERE work_key = ? AND source = ? '
    'ORDER BY web, (title_norm = ?) DESC, (title_norm = work_key) DESC, '
    '(author_norm = ?) DESC, update_rank, id',
    [book.key, other, book.title, book.author],
  )) {
    final candidate = _bookOf(r);
    if (!_manual(db, candidate, book.source)) return candidate;
  }
  return null;
}

_Book? _keyPartner(Database db, _Book book, String other) {
  final candidate = _keyCandidate(db, book, other);
  if (candidate == null) return null;
  return _keyCandidate(db, candidate, book.source)?.id == book.id
      ? candidate
      : null;
}

/// The best candidate for [book] among the books of [other] by the same
/// author with one title containing the other, closest in length first.
_Book? _authorCandidate(Database db, _Book book, String other) {
  if (book.author.isEmpty || book.title.length < 2) return null;
  for (final r in db.select(
    'SELECT $_columns FROM books '
    'WHERE source = ?1 AND author_norm = ?2 AND length(title_norm) >= 2 '
    'AND (instr(title_norm, ?3) > 0 OR instr(?3, title_norm) > 0) '
    'ORDER BY web, abs(length(title_norm) - length(?3)), update_rank, id',
    [other, book.author, book.title],
  )) {
    final candidate = _bookOf(r);
    if (!_manual(db, candidate, book.source) &&
        _keyPartner(db, candidate, book.source) == null) {
      return candidate;
    }
  }
  return null;
}

/// For a [book] that [_keyPartner] does not pair with a book of [other].
_Book? _authorPartner(Database db, _Book book, String other) {
  final candidate = _authorCandidate(db, book, other);
  if (candidate == null) return null;
  return _authorCandidate(db, candidate, book.source)?.id == book.id
      ? candidate
      : null;
}

/// Records a manual link (or, with [linked] false, a "not the same work").
void setWorkLink(Database db, BookRef a, BookRef b, {required bool linked}) {
  db.execute('BEGIN');
  try {
    // Every earlier link or unlink of either book toward the other's
    // source goes, whichever side stored it: a book has one say per source,
    // so two books never claim the same partner.
    for (final (book, other) in [(a, b.source), (b, a.source)]) {
      db.execute(
        'DELETE FROM work_links WHERE '
        '(source = ?1 AND book_id = ?2 AND other_source = ?3) OR '
        '(other_source = ?1 AND other_id = ?2 AND source = ?3)',
        [book.source, book.id, other],
      );
    }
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

/// One book's volume, as stored in a manual volume link.
typedef BookVolume = ({String source, int id, String name});

/// Manual volume links among [books] (source -> book id).
List<VolumeLink> loadVolumeLinks(Database db, Map<String, int> books) {
  final result = <VolumeLink>[];
  for (final r in db.select('SELECT * FROM volume_links')) {
    final a = r['source'] as String;
    final b = r['other_source'] as String;
    if (books[a] != r['book_id'] || books[b] != r['other_id']) continue;
    result.add((
      a: (source: a, name: r['volume'] as String),
      b: (source: b, name: r['other_volume'] as String),
      linked: r['linked'] == 1,
    ));
  }
  return result;
}

/// Records that [a] and [b] are the same volume ([linked]) or not. A link
/// replaces any earlier link of either volume to the other's book, so a
/// volume has at most one manual partner per book.
void setVolumeLink(
  Database db,
  BookVolume a,
  BookVolume b, {
  required bool linked,
}) {
  if (b.source.compareTo(a.source) < 0) (a, b) = (b, a);
  db.execute('BEGIN');
  try {
    db.execute(
      'DELETE FROM volume_links WHERE source = ? AND book_id = ? '
      'AND other_source = ? AND other_id = ? AND '
      '${linked ? '(volume = ? OR other_volume = ?)' : 'volume = ? AND other_volume = ?'}',
      [a.source, a.id, b.source, b.id, a.name, b.name],
    );
    db.execute(
      'INSERT INTO volume_links (source, book_id, volume, other_source, '
      'other_id, other_volume, linked) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [a.source, a.id, a.name, b.source, b.id, b.name, linked ? 1 : 0],
    );
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

/// Drops every manual volume link among [books], back to automatic pairing.
int clearVolumeLinks(Database db, Map<String, int> books) {
  var n = 0;
  for (final a in books.entries) {
    for (final b in books.entries) {
      if (a.key == b.key) continue;
      db.execute(
        'DELETE FROM volume_links WHERE source = ? AND book_id = ? '
        'AND other_source = ? AND other_id = ?',
        [a.key, a.value, b.key, b.value],
      );
      n += db.updatedRows;
    }
  }
  return n;
}

/// One row of the cross-source volume table: the same volume in each
/// source that has it, keyed by source.
class AlignedVolume {
  /// Unique within one table.
  final String key;
  final Map<String, String> names;

  /// Paired by position because the names gave no match.
  final bool byPosition;

  /// Paired by a manual link, which no automatic rule may change.
  final bool manual;

  AlignedVolume(
    this.key,
    this.names, {
    this.byPosition = false,
    this.manual = false,
  });
}

/// One source's copy of a volume, as a manual link names it.
typedef VolumeRef = ({String source, String name});

/// A manual correction of the volume table: [a] and [b] are the same
/// volume ([linked]) or must never share a row.
typedef VolumeLink = ({VolumeRef a, VolumeRef b, bool linked});

/// Pairs volumes of the same work across sources.
///
/// [volumes] maps source to its volume names in site order; [titles] maps
/// source to the book title there, which volume names often start with.
/// Rows follow the order of [primary]; volumes only another source has are
/// appended in that source's order.
///
/// Manual [links] come first. Then volumes whose subtitles (the name after
/// the book title and volume number) are the same or nearly so pair with
/// the [primary] one. When several such pairs disagree with the volume
/// numbers, the sources number the work differently (one numbers short
/// story collections with the main volumes, the other apart), so the rest
/// of that source does not pair by number; otherwise a subtitle pair that
/// contradicts the numbers is ignored. Then volumes pair by their key (the
/// same volume number, or the same name). Leftovers pair when one name
/// contains the other or the names differ only in digits, if that is the
/// only candidate. Last, when only subtitles or nothing paired two sources
/// that number alike and both have the same number of volumes left
/// (上冊 / 第一卷 上), those are paired in order and marked
/// [AlignedVolume.byPosition].
Future<List<AlignedVolume>> alignVolumes({
  required String primary,
  required Map<String, List<String>> volumes,
  required Map<String, String> titles,
  List<VolumeLink> links = const [],
}) async {
  final parsed = <String, List<_VolumeName>>{};
  for (final e in volumes.entries) {
    parsed[e.key] = await _volumeNames(titles[e.key] ?? '', e.value);
  }
  final keysBySource = {
    for (final e in parsed.entries) e.key: [for (final v in e.value) v.key],
  };
  bool exists(VolumeRef v) => volumes[v.source]?.contains(v.name) ?? false;
  final forced = <VolumeRef, VolumeRef>{};
  final apart = <VolumeRef, Set<VolumeRef>>{};
  for (final l in links) {
    if (!exists(l.a) || !exists(l.b) || l.a.source == l.b.source) continue;
    if (l.linked) {
      forced[l.a] = l.b;
      forced[l.b] = l.a;
    } else {
      (apart[l.a] ??= {}).add(l.b);
      (apart[l.b] ??= {}).add(l.a);
    }
  }
  final table = _Table(apart);

  final order = [primary, ...volumes.keys.where((s) => s != primary)];
  final primaryNames = volumes[primary] ?? const <String>[];
  // A volume of another source -> the primary volume its subtitle names.
  final bySubtitle = <VolumeRef, String>{};
  // Per source, primary volumes kept for their subtitle partner.
  final reserved = <String, Set<String>>{};
  // Sources that number the work differently from the primary one.
  final numberedApart = <String>{};
  final subtitleRows = <AlignedVolume>{};
  for (final source in order.skip(1)) {
    final names = volumes[source]!;
    final pairs = _pairBySubtitle(
      parsed[primary] ?? const [],
      parsed[source]!,
      (i, j) {
        final p = (source: primary, name: primaryNames[i]);
        final o = (source: source, name: names[j]);
        return !forced.containsKey(p) &&
            !forced.containsKey(o) &&
            !(apart[o]?.contains(p) ?? false);
      },
    );
    bool numbered(String key) => key.startsWith('n');
    var agree = 0;
    var differ = 0;
    for (final (i, j) in pairs) {
      final a = keysBySource[primary]![i];
      final b = keysBySource[source]![j];
      if (numbered(a) && numbered(b)) a == b ? agree++ : differ++;
    }
    final renumbered = differ >= 2 && differ > agree;
    if (renumbered) numberedApart.add(source);
    for (final (i, j) in pairs) {
      final a = keysBySource[primary]![i];
      final b = keysBySource[source]![j];
      if (!renumbered && numbered(a) && numbered(b) && a != b) continue;
      bySubtitle[(source: source, name: names[j])] = primaryNames[i];
      (reserved[source] ??= {}).add(primaryNames[i]);
    }
  }
  // key -> row indices still waiting for a partner
  final open = <String, List<int>>{};
  for (final source in order) {
    final names = volumes[source] ?? const [];
    final keys = keysBySource[source] ?? const [];
    for (var i = 0; i < names.length; i++) {
      final me = (source: source, name: names[i]);
      if (forced[me] case final partner?) {
        final row = table.rows.indexWhere(
          (r) =>
              r.names[partner.source] == partner.name &&
              !r.names.containsKey(source),
        );
        if (row >= 0) {
          table.rows[row].names[source] = me.name;
        } else {
          table.add(keys[i], {source: me.name}, manual: true);
        }
        continue;
      }
      if (bySubtitle[me] case final partner?) {
        final row = table.rows.indexWhere(
          (r) => r.names[primary] == partner && table.canJoin(r, me),
        );
        if (row >= 0) {
          table.rows[row].names[source] = me.name;
          subtitleRows.add(table.rows[row]);
          continue;
        }
      }
      final byNumber =
          !keys[i].startsWith('n') || !numberedApart.contains(source);
      final kept = reserved[source] ?? const {};
      final waiting = !byNumber
          ? null
          : open[keys[i]]?.where(
              (r) =>
                  table.canJoin(table.rows[r], me) &&
                  !kept.contains(table.rows[r].names[primary]),
            );
      if (waiting != null && waiting.isNotEmpty) {
        table.rows[waiting.first].names[source] = me.name;
        continue;
      }
      table.add(keys[i], {source: me.name});
      (open[keys[i]] ??= []).add(table.rows.length - 1);
    }
  }
  for (final source in order.skip(1)) {
    _pairByName(table, primary, source);
    // Order means nothing when the sources number apart.
    if (!numberedApart.contains(source)) {
      _pairByPosition(table, primary, source, subtitleRows);
    }
  }
  return table.rows;
}

class _Table {
  final rows = <AlignedVolume>[];
  final Map<VolumeRef, Set<VolumeRef>> _apart;
  final _usedKeys = <String>{};

  _Table(this._apart);

  void add(
    String key,
    Map<String, String> names, {
    bool manual = false,
    bool byPosition = false,
  }) {
    var unique = key;
    for (var n = 2; !_usedKeys.add(unique); n++) {
      unique = '$key#$n';
    }
    rows.add(
      AlignedVolume(unique, names, manual: manual, byPosition: byPosition),
    );
  }

  /// Whether an automatic rule may put [v] into [row].
  bool canJoin(AlignedVolume row, VolumeRef v) {
    if (row.manual || row.names.containsKey(v.source)) return false;
    final apart = _apart[v] ?? const {};
    return !row.names.entries.any(
      (e) => apart.contains((source: e.key, name: e.value)),
    );
  }

  /// Rows that only [source] has and an automatic rule may still pair.
  List<AlignedVolume> alone(String source) => [
    for (final r in rows)
      if (!r.manual && r.names.length == 1 && r.names.containsKey(source)) r,
  ];

  /// Replaces each key row of [partner] with it joined to its value row.
  void merge(
    Map<AlignedVolume, AlignedVolume> partner, {
    bool byPosition = false,
  }) {
    final taken = partner.values.toSet();
    final merged = [
      for (final r in rows)
        if (partner[r] case final other?)
          AlignedVolume(r.key, {
            ...r.names,
            ...other.names,
          }, byPosition: byPosition)
        else if (!taken.contains(r))
          r,
    ];
    rows
      ..clear()
      ..addAll(merged);
  }
}

// The text a named (not numbered) key compares by, without its "#n" suffix.
String? _keyText(AlignedVolume r) {
  if (!r.key.startsWith('t')) return null;
  final hash = r.key.indexOf('#');
  return r.key.substring(1, hash < 0 ? r.key.length : hash);
}

final _digitsOnly = RegExp(r'[0-9]+');

/// Short names never match this way, so "短篇" is not paired with "短篇集2".
const _minNameLength = 4;

bool _relatedNames(String a, String b) {
  if (a.length < _minNameLength || b.length < _minNameLength) return false;
  if (a.contains(b) || b.contains(a)) return true;
  // "短篇集1 照常运转" and "短篇集 照常运转"
  final bare = a.replaceAll(_digitsOnly, '');
  return bare.length >= _minNameLength && bare == b.replaceAll(_digitsOnly, '');
}

/// Pairs leftover named volumes of [source] with [primary] ones whose names
/// contain each other or differ only in digits, such as
/// "Alter.1 死神偶尔挥洒青春" and "短篇集 Alter.1 死神偶尔挥洒青春". Only a
/// candidate that is unique both ways is taken.
void _pairByName(_Table table, String primary, String source) {
  final waiting = [
    for (final r in table.rows)
      if (r.names.containsKey(primary) &&
          !r.manual &&
          !r.names.containsKey(source) &&
          _keyText(r) != null)
        r,
  ];
  final alone = [
    for (final r in table.alone(source))
      if (_keyText(r) != null) r,
  ];
  final partner = <AlignedVolume, AlignedVolume>{};
  for (final w in waiting) {
    final found = [
      for (final a in alone)
        if (_relatedNames(_keyText(w)!, _keyText(a)!) &&
            table.canJoin(w, (source: source, name: a.names[source]!)))
          a,
    ];
    if (found.length != 1) continue;
    final a = found.single;
    final rivals = waiting.where(
      (o) => _relatedNames(_keyText(o)!, _keyText(a)!),
    );
    if (rivals.length == 1) partner[w] = a;
  }
  if (partner.isNotEmpty) table.merge(partner);
}

/// Pairs the leftovers in order when nothing but [bySubtitle] rows paired
/// the two sources ("全一册" and "第一卷" next to a subtitle pair).
void _pairByPosition(
  _Table table,
  String primary,
  String source,
  Set<AlignedVolume> bySubtitle,
) {
  final anyMatch = table.rows.any(
    (r) =>
        !bySubtitle.contains(r) &&
        r.names.containsKey(primary) &&
        r.names.containsKey(source),
  );
  if (anyMatch) return;
  final waiting = [
    for (final r in table.rows)
      if (r.names.containsKey(primary) &&
          !r.manual &&
          !r.names.containsKey(source))
        r,
  ];
  final alone = table.alone(source);
  if (waiting.isEmpty || waiting.length != alone.length) return;
  final partner = {
    for (var i = 0; i < waiting.length; i++) waiting[i]: alone[i],
  };
  // Order is all this rule has, so one forbidden pair voids it.
  for (final e in partner.entries) {
    final v = (source: source, name: e.value.names[source]!);
    if (!table.canJoin(e.key, v)) return;
  }
  table.merge(partner, byPosition: true);
}

// Chinese numerals need 第 or a unit after them, so a name such as
// "一年后" is not taken for volume 1.
final _numberedVolume = [
  RegExp(r'^第([0-9]+|[零〇一二两三四五六七八九十百]+)'),
  RegExp(r'^([0-9]+)'),
  RegExp(r'^([零〇一二两三四五六七八九十百]+)(?:卷|集|部|册)'),
  // "Ep.1", "Vol.2" (lowercased, punctuation already removed).
  RegExp(r'^(?:ep|episode|vol|volume|part)([0-9]+)'),
];

/// A volume name's key (`n` plus the number when the name, after the book
/// title, starts with a volume number in Arabic or Chinese numerals, otherwise
/// `t` plus the normalized text) and its normalized subtitle: the
/// text after the book title and the volume number.
typedef _VolumeName = ({String key, String subtitle});

final _afterNumber = RegExp(r'^[卷集部册]');

// "短篇一", "特别篇2": a numbering of its own, not part of the subtitle.
final _collectionLabel = RegExp(
  r'^(?:短篇集?|特别篇|番外篇?)(?:[0-9]+|[零〇一二两三四五六七八九十百]+)',
);

Future<List<_VolumeName>> _volumeNames(String title, List<String> names) async {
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
          if (number != null) {
            return (
              key: 'n$number',
              subtitle: rest.substring(m!.end).replaceFirst(_afterNumber, ''),
            );
          }
        }
        // 上卷 and 上册 name the same thing.
        return (
          key: 't${rest.replaceAll('卷', '册')}',
          subtitle: rest.replaceFirst(_collectionLabel, ''),
        );
      }(),
  ];
}

/// How alike two subtitles must be to pair volumes (see [_subtitleScore]).
const _subtitleMatch = 0.6;

final _arabicNumber = RegExp(r'[0-9]+');
final _volumeLabel = RegExp(r'^[a-z]+[0-9]+');
const _partMarks = {'上', '中', '下'};

/// 1 for equal subtitles, 0.9 when one contains the other, a bare match
/// when both start with the same [label] such as "ss2", else the Dice
/// coefficient of their character bigrams, which tolerates another
/// translation of a word ("结束的day by day" and "终结的day by day").
/// Subtitles with different numbers or 上/中/下 parts never match.
double _subtitleScore(String a, String b, {String? label}) {
  if (a.length < 3 || b.length < 3) return 0;
  String numbers(String s) =>
      _arabicNumber.allMatches(s).map((m) => m[0]).join(',');
  final na = numbers(a);
  final nb = numbers(b);
  if (na.isNotEmpty && nb.isNotEmpty && na != nb) return 0;
  String part(String s) =>
      _partMarks.contains(s[s.length - 1]) ? s[s.length - 1] : '';
  if (part(a) != part(b)) return 0;
  if (a == b) return 1;
  final (short, long) = a.length <= b.length ? (a, b) : (b, a);
  if (short.length >= _minNameLength && long.contains(short)) return 0.9;
  // "SS2 能力实演旅行篇" and "SS2 俄罗斯能力实演篇": a shared label numbers
  // the volume even when the rest is translated apart.
  if (label != null &&
      _volumeLabel.firstMatch(a)?[0] == label &&
      _volumeLabel.firstMatch(b)?[0] == label) {
    return _subtitleMatch;
  }
  final counts = <String, int>{};
  for (var i = 0; i + 1 < a.length; i++) {
    final g = a.substring(i, i + 2);
    counts[g] = (counts[g] ?? 0) + 1;
  }
  var common = 0;
  for (var i = 0; i + 1 < b.length; i++) {
    final g = b.substring(i, i + 2);
    final left = counts[g] ?? 0;
    if (left > 0) {
      counts[g] = left - 1;
      common++;
    }
  }
  return 2 * common / (a.length - 1 + b.length - 1);
}

/// Pairs volumes of two sources whose subtitles match, best score first,
/// each volume at most once. A subtitle or label that several volumes of
/// one source share tells nothing and is skipped, and a volume with two
/// equally good candidates is left for a manual link. Returns (index in
/// [a], index in [b]).
List<(int, int)> _pairBySubtitle(
  List<_VolumeName> a,
  List<_VolumeName> b,
  bool Function(int i, int j) allowed,
) {
  Set<String> repeated(List<_VolumeName> vs) {
    final seen = <String>{};
    return {
      for (final v in vs)
        if (!seen.add(v.subtitle)) v.subtitle,
    };
  }

  final skipA = repeated(a);
  final skipB = repeated(b);
  // Labels such as "ss2" that exactly one volume on each side starts with.
  Set<String> uniqueLabels(List<_VolumeName> vs) {
    final counts = <String, int>{};
    for (final v in vs) {
      final l = _volumeLabel.firstMatch(v.subtitle)?[0];
      if (l != null) counts[l] = (counts[l] ?? 0) + 1;
    }
    return {
      for (final e in counts.entries)
        if (e.value == 1) e.key,
    };
  }

  final labels = uniqueLabels(a).intersection(uniqueLabels(b));
  final candidates = <(double, int, int)>[];
  for (var i = 0; i < a.length; i++) {
    if (skipA.contains(a[i].subtitle)) continue;
    for (var j = 0; j < b.length; j++) {
      if (skipB.contains(b[j].subtitle)) continue;
      final label = _volumeLabel.firstMatch(a[i].subtitle)?[0];
      final score = _subtitleScore(
        a[i].subtitle,
        b[j].subtitle,
        label: labels.contains(label) ? label : null,
      );
      if (score >= _subtitleMatch && allowed(i, j)) {
        candidates.add((score, i, j));
      }
    }
  }
  candidates.sort((x, y) => y.$1.compareTo(x.$1));
  final usedA = <int>{};
  final usedB = <int>{};
  final pairs = <(int, int)>[];
  for (final (score, i, j) in candidates) {
    if (usedA.contains(i) || usedB.contains(j)) continue;
    final tied = candidates.any(
      (o) =>
          o.$1 == score &&
          (o.$2 == i) != (o.$3 == j) &&
          !usedA.contains(o.$2) &&
          !usedB.contains(o.$3),
    );
    usedA.add(i);
    usedB.add(j);
    if (!tied) pairs.add((i, j));
  }
  return pairs;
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
