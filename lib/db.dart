import 'package:sqlite3/sqlite3.dart';

/// Opens the application database and applies the schema.
///
/// All modules share this single connection; the server is single-isolate so
/// no locking beyond SQLite's own is required.
Database openAppDatabase(String path) {
  final db = sqlite3.open(path);
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA foreign_keys = ON');
  migrate(db);
  return db;
}

/// In-memory database with the same schema, for tests.
Database openMemoryDatabase() {
  final db = sqlite3.openInMemory();
  migrate(db);
  return db;
}

const _schemaVersion = 3;

void migrate(Database db) {
  final current = db.select('PRAGMA user_version').first.columnAt(0) as int;
  if (current >= _schemaVersion) return;
  if (current < 1) _createV1(db);
  if (current < 2) {
    // Queue order, changeable by the user; ties fall back to id.
    db.execute(
      'ALTER TABLE jobs ADD COLUMN queue_pos INTEGER NOT NULL DEFAULT 0',
    );
    db.execute('UPDATE jobs SET queue_pos = id');
  }
  if (current < 3) {
    // Quality signals read from each file (lib/epub/quality.dart). NULL
    // images means not analysed yet; the server backfills those at start.
    db.execute(
      "ALTER TABLE downloads ADD COLUMN editions TEXT NOT NULL DEFAULT ''",
    );
    db.execute(
      "ALTER TABLE downloads ADD COLUMN sources TEXT NOT NULL DEFAULT ''",
    );
    db.execute('ALTER TABLE downloads ADD COLUMN images INTEGER');
    db.execute('ALTER TABLE downloads ADD COLUMN missing_images INTEGER');
    db.execute(
      'ALTER TABLE jobs ADD COLUMN missing_images INTEGER NOT NULL DEFAULT 0',
    );
  }
  db.execute('PRAGMA user_version = $_schemaVersion');
}

void _createV1(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS books (
      id          INTEGER PRIMARY KEY,
      title       TEXT NOT NULL,
      title_norm  TEXT NOT NULL,
      author      TEXT NOT NULL DEFAULT '',
      author_norm TEXT NOT NULL DEFAULT '',
      tags        TEXT NOT NULL DEFAULT '',
      tags_norm   TEXT NOT NULL DEFAULT '',
      status      TEXT NOT NULL DEFAULT '',
      words       TEXT NOT NULL DEFAULT '',
      rating      TEXT NOT NULL DEFAULT '',
      intro       TEXT NOT NULL DEFAULT '',
      cover_url   TEXT NOT NULL DEFAULT '',
      update_rank INTEGER NOT NULL DEFAULT 0,
      indexed_at  TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS books_update_rank ON books(update_rank);

    CREATE TABLE IF NOT EXISTS kv (
      key   TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS jobs (
      id             INTEGER PRIMARY KEY AUTOINCREMENT,
      book_id        INTEGER NOT NULL,
      book_title     TEXT NOT NULL,
      volumes_json   TEXT NOT NULL,
      merge          INTEGER NOT NULL DEFAULT 0,
      chapter_title  INTEGER NOT NULL DEFAULT 0,
      traditional    INTEGER NOT NULL DEFAULT 0,
      origin         TEXT NOT NULL DEFAULT 'manual',
      status         TEXT NOT NULL DEFAULT 'queued',
      progress_done  INTEGER NOT NULL DEFAULT 0,
      progress_total INTEGER NOT NULL DEFAULT 0,
      current_label  TEXT NOT NULL DEFAULT '',
      message        TEXT NOT NULL DEFAULT '',
      created_at     TEXT NOT NULL,
      started_at     TEXT,
      finished_at    TEXT
    );
    CREATE INDEX IF NOT EXISTS jobs_status ON jobs(status);

    CREATE TABLE IF NOT EXISTS downloads (
      id            INTEGER PRIMARY KEY AUTOINCREMENT,
      book_id       INTEGER NOT NULL,
      book_title    TEXT NOT NULL,
      volume_name   TEXT NOT NULL,
      volume_key    TEXT NOT NULL,
      chapter_count INTEGER NOT NULL,
      variant       TEXT NOT NULL,
      merged        INTEGER NOT NULL DEFAULT 0,
      file_path     TEXT NOT NULL,
      file_size     INTEGER NOT NULL DEFAULT 0,
      job_id        INTEGER,
      created_at    TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS downloads_book ON downloads(book_id);

    CREATE TABLE IF NOT EXISTS follows (
      book_id         INTEGER PRIMARY KEY,
      book_title      TEXT NOT NULL,
      auto_download   INTEGER NOT NULL DEFAULT 0,
      traditional     INTEGER NOT NULL DEFAULT 0,
      has_update      INTEGER NOT NULL DEFAULT 0,
      update_summary  TEXT NOT NULL DEFAULT '',
      last_checked_at TEXT
    );
  ''');
}

String nowIso() => DateTime.now().toUtc().toIso8601String();
