import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../engines/protocol.dart';
import '../sources/sources.dart';
import 'listing_parser.dart';
import 'normalize.dart';
import 'source_indexer.dart';
import 'work_key.dart';

export 'source_indexer.dart';

const _source = bilinovel;
const _kvNextPage = 'catalog.bilinovel.full.next_page';
const _kvFullDone = 'catalog.bilinovel.full.done_at';
const _kvIncDone = 'catalog.bilinovel.incremental.done_at';
const _kvIncNext = 'catalog.bilinovel.incremental.next_page';
const _kvWebDone = 'catalog.bilinovel.web.done_at';
const _fetchAttempts = 3;

/// Crawls bilinovel's "recently updated" listing into the `books` table.
class CatalogIndexer implements SourceIndexer {
  @override
  String get source => _source;

  final Database db;
  final Future<String> Function(int page) fetchPage;

  /// A page of the listing filtered to the site's web novels ("Web轻小说"),
  /// which marks books as web versions; null skips marking.
  final Future<String> Function(int page)? fetchWebPage;
  final Duration pageDelay;
  final int incrementalMaxPages;
  final Duration retryBaseDelay;
  final Duration staleAfter;

  /// How often the whole listing is read again, which picks up renamed
  /// books that were not otherwise updated.
  final Duration fullEvery;

  IndexState _state = IndexState.idle;
  int _pagesDone = 0;
  int _pagesTotal = 0;
  String? _error;
  bool _running = false;

  CatalogIndexer(
    this.db, {
    required this.fetchPage,
    this.fetchWebPage,
    this.pageDelay = const Duration(seconds: 6),
    this.incrementalMaxPages = 1000,
    this.retryBaseDelay = const Duration(seconds: 5),
    this.staleAfter = const Duration(hours: 24),
    this.fullEvery = const Duration(days: 7),
  });

  @override
  IndexStatus get status => IndexStatus(
    state: _state,
    pagesDone: _pagesDone,
    pagesTotal: _pagesTotal,
    bookCount: countBooks(db, _source),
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
  ///
  /// The listing is ordered by update time, so the first unchanged page
  /// means everything older is known, however long the service was down.
  /// A crawl that failed part way records its page: the pages before it are
  /// unchanged on the next run, which must not stop there.
  Future<void> updateIncremental() => _guarded(IndexState.updating, () async {
    final resumeAt = int.tryParse(_kvGet(_kvIncNext) ?? '') ?? 1;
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
      if (page >= _pagesTotal || (!changed && page >= resumeAt)) break;
      _kvSet(_kvIncNext, '${page + 1}');
    }
    db.execute('DELETE FROM kv WHERE key = ?', [_kvIncNext]);
    _kvSet(_kvIncDone, nowIso());
  });

  /// Reads the whole web novel listing and marks exactly the books on it
  /// as web versions. Marks change only after every page was read, so a
  /// failed walk leaves the previous marks in place.
  Future<void> markWeb() => _guarded(IndexState.updating, () async {
    final fetch = fetchWebPage;
    if (fetch == null) return;
    final ids = <int>{};
    _pagesDone = 0;
    _pagesTotal = 0;
    for (var page = 1; page == 1 || page <= _pagesTotal; page++) {
      if (page > 1) await _delay();
      final parsed = await _fetchParsed(page, fetch);
      if ((parsed.totalPages ?? page) > _pagesTotal) {
        _pagesTotal = parsed.totalPages ?? page;
      }
      ids.addAll([for (final e in parsed.entries) e.id]);
      _pagesDone = page;
    }
    db.execute('BEGIN');
    try {
      db.execute("UPDATE books SET web = 0 WHERE source = '$_source'");
      final mark = db.prepare(
        "UPDATE books SET web = 1 WHERE source = '$_source' AND id = ?",
      );
      try {
        for (final id in ids) {
          mark.execute([id]);
        }
      } finally {
        mark.close();
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    _kvSet(_kvWebDone, nowIso());
  });

  @override
  Future<void> ensureFresh() async {
    if (_running) return;
    final now = DateTime.now().toUtc();
    final full = DateTime.tryParse(_kvGet(_kvFullDone) ?? '');
    final last = _lastDone();
    if (full == null ||
        _kvGet(_kvNextPage) != null ||
        now.difference(full) > fullEvery) {
      await buildFull();
    } else if (last == null || now.difference(last) > staleAfter) {
      await updateIncremental();
    }
    // After the listing, so books it just added can be marked.
    final web = DateTime.tryParse(_kvGet(_kvWebDone) ?? '');
    if (fetchWebPage != null &&
        (web == null || now.difference(web) > staleAfter)) {
      await markWeb();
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
      _error = errorText(e);
    } finally {
      _running = false;
    }
  }

  Future<void> _delay() async {
    if (pageDelay > Duration.zero) await Future<void>.delayed(pageDelay);
  }

  Future<ListingPage> _fetchParsed(
    int page, [
    Future<String> Function(int page)? fetch,
  ]) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final parsed = parseListingPage(await (fetch ?? fetchPage)(page));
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
    final keys = await workKeys(titles);
    final n = entries.length;
    final now = nowIso();
    var changed = false;
    db.execute('BEGIN');
    try {
      final select = db.prepare(
        'SELECT title, status, words, tags FROM books '
        "WHERE source = '$_source' AND id = ?",
      );
      final upsert = db.prepare('''
        INSERT INTO books (source, id, title, title_norm, author, author_norm,
          tags, tags_norm, status, words, rating, intro, cover_url,
          update_rank, work_key, indexed_at)
        VALUES ('$_source', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source, id) DO UPDATE SET
          title = excluded.title, title_norm = excluded.title_norm,
          author = excluded.author, author_norm = excluded.author_norm,
          tags = excluded.tags, tags_norm = excluded.tags_norm,
          status = excluded.status, words = excluded.words,
          rating = excluded.rating, intro = excluded.intro,
          cover_url = excluded.cover_url, update_rank = excluded.update_rank,
          work_key = excluded.work_key, indexed_at = excluded.indexed_at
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
            keys[i],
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
