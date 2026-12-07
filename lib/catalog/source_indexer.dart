import 'package:sqlite3/sqlite3.dart';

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

/// Keeps one source's part of the `books` table current.
abstract interface class SourceIndexer {
  String get source;
  IndexStatus get status;

  /// Runs whatever crawl is due; returns immediately when one is running.
  Future<void> ensureFresh();
}

int countBooks(Database db, String source) =>
    db
            .select('SELECT COUNT(*) FROM books WHERE source = ?', [source])
            .first
            .columnAt(0)
        as int;
