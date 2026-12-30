import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../engines/protocol.dart';
import 'normalize.dart';
import 'source_indexer.dart';
import 'work_key.dart';

/// Streams probe results for an id range (an engine's `probe` command).
typedef Prober = Stream<ProbeEntry> Function(int from, int to);

/// Indexes a source that has no usable book list by probing book pages one
/// id at a time through its engine (wenku8 lists books only to logged-in
/// users). A full pass walks ids from 1 until [missStop] consecutive ids are
/// missing; it resumes after restarts and repeats every [fullEvery]. Daily
/// passes probe only past the highest known id.
class ProbeIndexer implements SourceIndexer {
  @override
  final String source;
  final Database db;
  final Prober probe;
  final int batchSize;
  final int missStop;
  final Duration fullEvery;
  final Duration newEvery;

  /// How long a book found missing is kept before a walk that finds it
  /// missing again deletes it.
  final Duration missingGrace;

  final _run = IndexRun();

  ProbeIndexer(
    this.db, {
    required this.source,
    required this.probe,
    this.batchSize = 50,
    this.missStop = 50,
    this.fullEvery = const Duration(days: 7),
    this.newEvery = const Duration(hours: 24),
    this.missingGrace = const Duration(days: 1),
  });

  String get _kvNext => 'catalog.$source.full.next_id';
  String get _kvFullDone => 'catalog.$source.full.done_at';
  String get _kvNewDone => 'catalog.$source.incremental.done_at';

  @override
  IndexStatus get status =>
      _run.status(bookCount: countBooks(db, source), lastUpdated: _lastDone());

  @override
  Future<void> ensureFresh() async {
    if (_run.running) return;
    final full = DateTime.tryParse(kvGet(db, _kvFullDone) ?? '');
    final now = DateTime.now().toUtc();
    if (kvGet(db, _kvNext) != null ||
        full == null ||
        now.difference(full) > fullEvery) {
      await buildFull();
      return;
    }
    final last = _lastDone();
    if (last == null || now.difference(last) > newEvery) await probeNew();
  }

  /// Probes every id from the saved position (1 at first), then marks the
  /// pass done. Books that disappeared are removed.
  Future<void> buildFull() => _run.guarded(IndexState.building, () async {
    final start = int.tryParse(kvGet(db, _kvNext) ?? '') ?? 1;
    _run.done = start - 1;
    _run.total = _maxId();
    await _walk(start, onBatch: (next) => kvSet(db, _kvNext, '$next'));
    kvDelete(db, _kvNext);
    kvSet(db, _kvFullDone, nowIso());
  });

  /// Probes ids past the highest known one, to pick up new books.
  Future<void> probeNew() => _run.guarded(IndexState.updating, () async {
    final start = _maxId() + 1;
    _run.done = 0;
    _run.total = missStop;
    await _walk(start);
    kvSet(db, _kvNewDone, nowIso());
  });

  /// Probes batches from [start] until [missStop] consecutive ids past the
  /// highest known id are missing. Gives up (keeping the saved position)
  /// after [missStop] consecutive ids that failed to load: the site is down,
  /// and walking on would never meet a run of missing ids.
  Future<void> _walk(int start, {void Function(int next)? onBatch}) async {
    var id = start;
    var misses = 0;
    var failures = 0;
    while (true) {
      final to = id + batchSize - 1;
      final entries = await _retryErrors(await probe(id, to).toList());
      // An engine that reports no id at all says nothing about where the
      // catalog ends; going on would walk the ids without end.
      if (entries.isEmpty) {
        throw StateError('引擎沒有回報任何書號（$id 到 $to）');
      }
      final known = _maxId();
      for (final e in entries) {
        if (e.error != null) {
          failures++;
          continue;
        }
        failures = 0;
        if (e.missing && e.id > known) {
          misses++;
        } else if (!e.missing) {
          misses = 0;
        }
      }
      if (failures >= missStop) {
        throw StateError('連續 $failures 本書讀取失敗，網站可能暫時無法連線');
      }
      await _store(entries);
      _run.done += entries.length;
      if (_run.total < _maxId()) _run.total = _maxId();
      id = to + 1;
      onBatch?.call(id);
      if (misses >= missStop) break;
    }
  }

  /// Probes each id that failed once more. An id that errors is not stored,
  /// yet the walk moves past it, so without this it would stay unindexed
  /// until the next full pass. A batch that mostly failed means the site is
  /// down; retrying it would only double the load.
  Future<List<ProbeEntry>> _retryErrors(List<ProbeEntry> entries) async {
    final failed = entries.where((e) => e.error != null).length;
    if (failed == 0 || failed * 2 >= entries.length) return entries;
    return [
      for (final e in entries)
        if (e.error == null)
          e
        else
          (await probe(
            e.id,
            e.id,
          ).toList()).firstWhere((r) => r.id == e.id, orElse: () => e),
    ];
  }

  Future<void> _store(List<ProbeEntry> entries) async {
    final found = [
      for (final e in entries)
        if (!e.missing && e.error == null) e,
    ];
    final gone = [
      for (final e in entries)
        if (e.missing) e.id,
    ];
    final n = found.length;
    final norm = await normalizeAll([
      for (final e in found) e.title,
      for (final e in found) e.author,
      for (final e in found) e.tags.join(' '),
    ]);
    final keys = await workKeys([for (final e in found) e.title]);
    final now = nowIso();
    db.execute('BEGIN');
    try {
      final upsert = db.prepare('''
        INSERT INTO books (source, id, title, title_norm, author, author_norm,
          tags, tags_norm, status, words, rating, intro, cover_url,
          update_rank, blocked, work_key, indexed_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source, id) DO UPDATE SET
          title = excluded.title, title_norm = excluded.title_norm,
          author = excluded.author, author_norm = excluded.author_norm,
          tags = excluded.tags, tags_norm = excluded.tags_norm,
          status = excluded.status, words = excluded.words,
          intro = excluded.intro, cover_url = excluded.cover_url,
          update_rank = excluded.update_rank, blocked = excluded.blocked,
          work_key = excluded.work_key, indexed_at = excluded.indexed_at,
          missing_at = NULL
      ''');
      try {
        for (var i = 0; i < n; i++) {
          final e = found[i];
          upsert.execute([
            source,
            e.id,
            e.title,
            norm[i],
            e.author,
            norm[n + i],
            e.tags.join(' '),
            norm[2 * n + i],
            e.status,
            e.words,
            e.description,
            e.coverUrl,
            updateRank(e.updated),
            e.blocked ? 1 : 0,
            keys[i],
            now,
          ]);
        }
      } finally {
        upsert.close();
      }
      // A book seen missing is kept until a later walk (at least
      // [missingGrace] on) finds it missing again: one error page that looks
      // like a missing book must not drop it from search.
      final graceStart = DateTime.now()
          .toUtc()
          .subtract(missingGrace)
          .toIso8601String();
      for (final id in gone) {
        db.execute(
          'DELETE FROM books WHERE source = ? AND id = ? '
          'AND missing_at IS NOT NULL AND missing_at < ?',
          [source, id, graceStart],
        );
        db.execute(
          'UPDATE books SET missing_at = ? '
          'WHERE source = ? AND id = ? AND missing_at IS NULL',
          [now, source, id],
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  int _maxId() =>
      db
              .select('SELECT MAX(id) FROM books WHERE source = ?', [source])
              .first
              .columnAt(0)
          as int? ??
      0;

  DateTime? _lastDone() => latestKvTime(db, [_kvFullDone, _kvNewDone]);
}

/// Search breaks ties by ascending rank, so newer update dates must rank
/// lower; books without a date sort last.
int updateRank(String updated) {
  final digits = updated.replaceAll(RegExp(r'\D'), '');
  final date = digits.length == 8 ? int.parse(digits) : 0;
  return 100000000 - date;
}
