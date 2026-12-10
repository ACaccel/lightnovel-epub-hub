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

/// The schema this build writes; an import refuses anything newer.
const schemaVersion = 14;

/// Applies schema steps up to [target]; tests pass a lower target to build
/// an older schema and then migrate it.
///
/// All steps and the new `user_version` commit together. SQLite DDL is
/// transactional, so a step that fails leaves the database at its old
/// version, and the next start runs the same steps again instead of meeting
/// half of them already applied.
void migrate(Database db, {int target = schemaVersion}) {
  final current = db.select('PRAGMA user_version').first.columnAt(0) as int;
  if (current >= target) return;
  db.execute('BEGIN IMMEDIATE');
  try {
    _applySteps(db, current, target);
    db.execute('PRAGMA user_version = $target');
    db.execute('COMMIT');
  } catch (_) {
    // Some errors (a full disk) already ended the transaction.
    if (!db.autocommit) db.execute('ROLLBACK');
    rethrow;
  }
}

void _applySteps(Database db, int current, int target) {
  if (current < 1) _createV1(db);
  if (current < 2 && target >= 2) {
    // Queue order, changeable by the user; ties fall back to id.
    db.execute(
      'ALTER TABLE jobs ADD COLUMN queue_pos INTEGER NOT NULL DEFAULT 0',
    );
    db.execute('UPDATE jobs SET queue_pos = id');
  }
  if (current < 3 && target >= 3) {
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
  if (current < 4 && target >= 4) _migrateV4(db);
  if (current < 5 && target >= 5) _migrateV5(db);
  if (current < 6 && target >= 6) {
    // Chapters of volumes a resumed job stored before it was interrupted;
    // they count as done but not towards the current run's speed.
    db.execute(
      'ALTER TABLE jobs ADD COLUMN progress_base INTEGER NOT NULL DEFAULT 0',
    );
  }
  if (current < 7 && target >= 7) {
    // What the last follow check found, as JSON lists of volume names, and
    // why it failed; update_summary stays as the readable sentence.
    db.execute(
      "ALTER TABLE follows ADD COLUMN new_volumes TEXT NOT NULL DEFAULT '[]'",
    );
    db.execute(
      "ALTER TABLE follows ADD COLUMN changed_volumes TEXT NOT NULL DEFAULT '[]'",
    );
    db.execute(
      "ALTER TABLE follows ADD COLUMN check_error TEXT NOT NULL DEFAULT ''",
    );
  }
  if (current < 8 && target >= 8) {
    // bilinovel probes before this counted only the visible part of the
    // illustration page; they are a cache, so drop them to be measured again.
    db.execute("DELETE FROM probes WHERE source = 'bilinovel'");
  }
  if (current < 9 && target >= 9) {
    // Manual corrections of the cross-source volume table; the side with
    // the smaller source name is stored first.
    db.execute('''
      CREATE TABLE volume_links (
        source       TEXT NOT NULL,
        book_id      INTEGER NOT NULL,
        volume       TEXT NOT NULL,
        other_source TEXT NOT NULL,
        other_id     INTEGER NOT NULL,
        other_volume TEXT NOT NULL,
        linked       INTEGER NOT NULL,
        PRIMARY KEY (source, book_id, volume, other_source, other_id,
          other_volume)
      )
    ''');
    // bilinovel answered most probe requests with a cut-off page (the probe
    // sent no Accept header), which read as volumes without illustrations.
    db.execute("DELETE FROM probes WHERE source = 'bilinovel'");
  }
  if (current < 10 && target >= 10) {
    // When a catalog walk last found the book missing; the book is deleted
    // only when a later walk finds it missing again (a site error page can
    // look like a missing book).
    db.execute('ALTER TABLE books ADD COLUMN missing_at TEXT');
  }
  if (current < 11 && target >= 11) {
    // 1 when the source files the book under its web novels, set by a walk
    // of that listing; matching prefers the 文庫 book of the same work.
    db.execute('ALTER TABLE books ADD COLUMN web INTEGER NOT NULL DEFAULT 0');
  }
  if (current < 12 && target >= 12) {
    // The job list (polled every 1.5 s) looks up each job's files, and
    // placement, deletion and conversion look files up by path.
    db.execute('CREATE INDEX downloads_job ON downloads(job_id)');
    db.execute('CREATE INDEX downloads_file ON downloads(file_path)');
  }
  if (current < 13 && target >= 13) {
    // 1 when the file names no edition and one was inferred from a fan
    // translator's credit (inferEdition). Files without an edition are
    // analysed again, as the credit reading now knows more forms.
    db.execute(
      'ALTER TABLE downloads ADD COLUMN edition_inferred INTEGER NOT NULL '
      'DEFAULT 0',
    );
    db.execute("UPDATE downloads SET images = NULL WHERE editions = ''");
  }
  if (current < 14 && target >= 14) {
    // Probes read credits like downloaded files now (resolveEditions).
    // Probes without an edition kept no credit lines to read again, so they
    // are dropped and sampled again when the book is next opened.
    db.execute(
      'ALTER TABLE probes ADD COLUMN edition_inferred INTEGER NOT NULL '
      'DEFAULT 0',
    );
    db.execute("DELETE FROM probes WHERE editions = '' AND error IS NULL");
  }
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

/// Multiple sources: every book-keyed table gains a `source`, and tables
/// keyed by book id alone are rebuilt with (source, id) keys. Existing rows
/// all came from bilinovel.
void _migrateV4(Database db) {
  db.execute('''
    CREATE TABLE books_v4 (
      source      TEXT NOT NULL,
      id          INTEGER NOT NULL,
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
      blocked     INTEGER NOT NULL DEFAULT 0,
      work_key    TEXT NOT NULL DEFAULT '',
      indexed_at  TEXT NOT NULL,
      PRIMARY KEY (source, id)
    );
    INSERT INTO books_v4 (source, id, title, title_norm, author, author_norm,
      tags, tags_norm, status, words, rating, intro, cover_url, update_rank,
      indexed_at)
    SELECT 'bilinovel', id, title, title_norm, author, author_norm, tags,
      tags_norm, status, words, rating, intro, cover_url, update_rank,
      indexed_at FROM books;
    DROP TABLE books;
    ALTER TABLE books_v4 RENAME TO books;
    CREATE INDEX books_update_rank ON books(source, update_rank);
    CREATE INDEX books_work_key ON books(work_key);

    ALTER TABLE jobs ADD COLUMN source TEXT NOT NULL DEFAULT 'bilinovel';
    ALTER TABLE downloads ADD COLUMN source TEXT NOT NULL DEFAULT 'bilinovel';
    DROP INDEX IF EXISTS downloads_book;
    CREATE INDEX downloads_book ON downloads(source, book_id);

    CREATE TABLE follows_v4 (
      source          TEXT NOT NULL,
      book_id         INTEGER NOT NULL,
      book_title      TEXT NOT NULL,
      auto_download   INTEGER NOT NULL DEFAULT 0,
      traditional     INTEGER NOT NULL DEFAULT 0,
      has_update      INTEGER NOT NULL DEFAULT 0,
      update_summary  TEXT NOT NULL DEFAULT '',
      last_checked_at TEXT,
      PRIMARY KEY (source, book_id)
    );
    INSERT INTO follows_v4 SELECT 'bilinovel', book_id, book_title,
      auto_download, traditional, has_update, update_summary, last_checked_at
      FROM follows;
    DROP TABLE follows;
    ALTER TABLE follows_v4 RENAME TO follows;

    -- Manual corrections of the automatic cross-source match; linked = 0
    -- says two books are different works.
    CREATE TABLE work_links (
      source       TEXT NOT NULL,
      book_id      INTEGER NOT NULL,
      other_source TEXT NOT NULL,
      other_id     INTEGER NOT NULL,
      linked       INTEGER NOT NULL,
      PRIMARY KEY (source, book_id, other_source)
    );
  ''');
  // Catalog keys now name the source; the bilinovel crawl keeps its state.
  db.execute(
    "UPDATE kv SET key = 'catalog.bilinovel.' || substr(key, 9) "
    "WHERE key LIKE 'catalog.%' AND key NOT LIKE 'catalog.bilinovel.%'",
  );
}

/// Pre-download probes (lib/probe/): one row per sampled volume, valid
/// while the volume's chapter-list key is unchanged.
void _migrateV5(Database db) {
  db.execute('''
    CREATE TABLE probes (
      source        TEXT NOT NULL,
      book_id       INTEGER NOT NULL,
      volume_key    TEXT NOT NULL,
      volume_name   TEXT NOT NULL,
      editions      TEXT NOT NULL DEFAULT '',
      credit_groups TEXT NOT NULL DEFAULT '',
      illustrations INTEGER,
      illustrations_partial INTEGER NOT NULL DEFAULT 0,
      images_checked INTEGER NOT NULL DEFAULT 0,
      images_dead   INTEGER NOT NULL DEFAULT 0,
      sample_chars  INTEGER,
      blocked       INTEGER NOT NULL DEFAULT 0,
      error         TEXT,
      probed_at     TEXT NOT NULL,
      PRIMARY KEY (source, book_id, volume_key)
    );
  ''');
}

String nowIso() => DateTime.now().toUtc().toIso8601String();
