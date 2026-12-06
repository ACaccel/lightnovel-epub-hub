import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import 'listing_parser.dart';
import 'normalize.dart';

enum IndexState { idle, building, updating, error }

class IndexStatus {
  final IndexState state;
  final int pagesDone;
  final int pagesTotal;
  final int bookCount;
  final DateTime? lastUpdated;
  final String? error;

  const IndexStatus({
    required this.state,
    required this.pagesDone,
    required this.pagesTotal,
    required this.bookCount,
    this.lastUpdated,
    this.error,
  });

  Map<String, Object?> toJson() => {
    'state': state.name,
    'pagesDone': pagesDone,
    'pagesTotal': pagesTotal,
    'bookCount': bookCount,
    'lastUpdated': lastUpdated?.toUtc().toIso8601String(),
    if (error != null) 'error': error,
  };
}

const _kvNextPage = 'catalog.full.next_page';
const _kvFullDone = 'catalog.full.done_at';
const _kvIncDone = 'catalog.incremental.done_at';
const _fetchAttempts = 3;

/// Crawls the site's "recently updated" listing into the `books` table.
class CatalogIndexer {
  final Database db;
  final Future<String> Function(int page) fetchPage;
  final Duration pageDelay;
  final int incrementalMaxPages;
  final Duration retryBaseDelay;
  final Duration staleAfter;

  IndexState _state = IndexState.idle;
  int _pagesDone = 0;
  int _pagesTotal = 0;
  String? _error;
  bool _running = false;

  CatalogIndexer(
    this.db, {
    required this.fetchPage,
    this.pageDelay = const Duration(seconds: 6),
    this.incrementalMaxPages = 10,
    this.retryBaseDelay = const Duration(seconds: 5),
    this.staleAfter = const Duration(hours: 24),
  });

  IndexStatus get status => IndexStatus(
    state: _state,
    pagesDone: _pagesDone,
    pagesTotal: _pagesTotal,
    bookCount: db.select('SELECT COUNT(*) FROM books').first.columnAt(0) as int,
    lastUpdated: _lastDone(),
    error: _error,
  );

  /// Crawls every page, resuming from the persisted page after a restart.
  Future<void> buildFull() => _guarded(IndexState.building, () async {
    var page = int.tryParse(_kvGet(_kvNextPage) ?? '') ?? 1;
    if (page < 1) page = 1;
    var first = true;
    _pagesDone = page - 1;
    while (_pagesTotal == 0 || page <= _pagesTotal) {
      if (!first) await _delay();
      first = false;
      final parsed = await _fetchParsed(page);
      if (parsed.totalPages != null) _pagesTotal = parsed.totalPages!;
      if (_pagesTotal == 0) _pagesTotal = page;
      await _upsert(parsed.entries, page);
      _pagesDone = page;
      page++;
      if (page <= _pagesTotal) {
        _kvSet(_kvNextPage, '$page');
      }
    }
    _kvSet(_kvFullDone, nowIso());
    db.execute('DELETE FROM kv WHERE key = ?', [_kvNextPage]);
  });

  /// Re-reads the newest pages until one contains no new or changed book.
  Future<void> updateIncremental() => _guarded(IndexState.updating, () async {
    _pagesDone = 0;
    _pagesTotal = incrementalMaxPages;
    for (var page = 1; page <= incrementalMaxPages; page++) {
      if (page > 1) await _delay();
      final parsed = await _fetchParsed(page);
      if (parsed.totalPages != null && parsed.totalPages! < _pagesTotal) {
        _pagesTotal = parsed.totalPages!;
      }
      final changed = await _upsert(parsed.entries, page);
      _pagesDone = page;
      if (!changed || page >= _pagesTotal) break;
    }
    _kvSet(_kvIncDone, nowIso());
  });

  Future<void> ensureFresh() async {
    if (_running) return;
    if (_kvGet(_kvFullDone) == null) {
      await buildFull();
      return;
    }
    final last = _lastDone();
    if (last == null || DateTime.now().toUtc().difference(last) > staleAfter) {
      await updateIncremental();
    }
  }

  Future<void> _guarded(IndexState state, Future<void> Function() body) async {
    if (_running) return;
    _running = true;
    _state = state;
    _error = null;
    try {
      await body();
      _state = IndexState.idle;
    } catch (e) {
      _state = IndexState.error;
      _error = '$e';
    } finally {
      _running = false;
    }
  }

  Future<void> _delay() async {
    if (pageDelay > Duration.zero) await Future<void>.delayed(pageDelay);
  }

  Future<ListingPage> _fetchParsed(int page) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final parsed = parseListingPage(await fetchPage(page));
        if (parsed.entries.isEmpty && page == 1) {
          throw StateError('listing page $page contained no books');
        }
        return parsed;
      } catch (_) {
        if (attempt >= _fetchAttempts) rethrow;
        await Future<void>.delayed(retryBaseDelay * (1 << (attempt - 1)));
      }
    }
  }

  /// Upserts entries of [page]; returns whether any book was new or changed.
  Future<bool> _upsert(List<ListingEntry> entries, int page) async {
    if (entries.isEmpty) return false;
    final titles = [for (final e in entries) e.title];
    final authors = [for (final e in entries) e.author];
    final tags = [for (final e in entries) e.tags.join(' ')];
    final norm = await normalizeAll([...titles, ...authors, ...tags]);
    final n = entries.length;
    final now = nowIso();
    var changed = false;
    db.execute('BEGIN');
    try {
      final select = db.prepare(
        'SELECT title, status, words, tags FROM books WHERE id = ?',
      );
      final upsert = db.prepare('''
        INSERT INTO books (id, title, title_norm, author, author_norm, tags,
          tags_norm, status, words, rating, intro, cover_url, update_rank,
          indexed_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          title = excluded.title, title_norm = excluded.title_norm,
          author = excluded.author, author_norm = excluded.author_norm,
          tags = excluded.tags, tags_norm = excluded.tags_norm,
          status = excluded.status, words = excluded.words,
          rating = excluded.rating, intro = excluded.intro,
          cover_url = excluded.cover_url, update_rank = excluded.update_rank,
          indexed_at = excluded.indexed_at
      ''');
      try {
        for (var i = 0; i < n; i++) {
          final e = entries[i];
          final old = select.select([e.id]);
          if (old.isEmpty ||
              old.first['title'] != e.title ||
              old.first['status'] != e.status ||
              old.first['words'] != e.words ||
              old.first['tags'] != tags[i]) {
            changed = true;
          }
          upsert.execute([
            e.id,
            e.title,
            norm[i],
            e.author,
            norm[n + i],
            tags[i],
            norm[2 * n + i],
            e.status,
            e.words,
            e.rating,
            e.intro,
            e.coverUrl,
            (page - 1) * 1000 + i,
            now,
          ]);
        }
      } finally {
        select.close();
        upsert.close();
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return changed;
  }

  String? _kvGet(String key) {
    final rows = db.select('SELECT value FROM kv WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void _kvSet(String key, String value) => db.execute(
    'INSERT INTO kv (key, value) VALUES (?, ?) '
    'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, value],
  );

  DateTime? _lastDone() {
    final times = [
      for (final k in [_kvFullDone, _kvIncDone])
        if (_kvGet(k) case final v?) DateTime.tryParse(v),
    ].whereType<DateTime>().toList()..sort();
    return times.isEmpty ? null : times.last;
  }
}
