import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../engines/protocol.dart';

enum IndexState { idle, building, updating, error }

class IndexStatus {
  final IndexState state;
  final int pagesDone;
  final int pagesTotal;
  final int bookCount;
  final DateTime? lastUpdated;
  final String? error;

  /// Whether [error] was the site limiting the request rate; the source
  /// health does not count that against the site.
  final bool rateLimited;

  const IndexStatus({
    required this.state,
    required this.pagesDone,
    required this.pagesTotal,
    required this.bookCount,
    this.lastUpdated,
    this.error,
    this.rateLimited = false,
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

/// Keeps one source's part of the `books` table current.
abstract interface class SourceIndexer {
  String get source;
  IndexStatus get status;

  /// Runs whatever crawl is due; returns immediately when one is running.
  Future<void> ensureFresh();
}

/// Progress and outcome of an indexer's crawls. [guarded] runs one crawl at
/// a time and records how it ended; the indexer sets [done] and [total] as
/// it goes.
class IndexRun {
  IndexState state = IndexState.idle;
  int done = 0;
  int total = 0;
  String? error;
  bool rateLimited = false;
  bool _running = false;

  /// Whether a crawl is running.
  bool get running => _running;

  /// Runs [body] as a crawl in [state]; returns at once when one is running.
  /// A failure is recorded, not thrown.
  Future<void> guarded(IndexState state, Future<void> Function() body) async {
    if (_running) return;
    _running = true;
    this.state = state;
    error = null;
    rateLimited = false;
    try {
      await body();
      this.state = IndexState.idle;
    } catch (e) {
      this.state = IndexState.error;
      error = errorText(e);
      rateLimited = isRateLimit(e);
    } finally {
      _running = false;
    }
  }

  IndexStatus status({required int bookCount, DateTime? lastUpdated}) =>
      IndexStatus(
        state: state,
        pagesDone: done,
        pagesTotal: total,
        bookCount: bookCount,
        lastUpdated: lastUpdated,
        error: error,
        rateLimited: rateLimited,
      );
}

/// The latest of the times stored in the `kv` table under [keys], or null
/// when none is set.
DateTime? latestKvTime(Database db, Iterable<String> keys) {
  final times = [
    for (final k in keys) DateTime.tryParse(kvGet(db, k) ?? ''),
  ].whereType<DateTime>().toList()..sort();
  return times.isEmpty ? null : times.last;
}

int countBooks(Database db, String source) =>
    db
            .select('SELECT COUNT(*) FROM books WHERE source = ?', [source])
            .first
            .columnAt(0)
        as int;
