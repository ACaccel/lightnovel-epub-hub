import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../library/download_record.dart';
import '../library/location.dart';
import '../update/app_update.dart';

/// Identifies an export archive; [_version] changes only when the archive
/// layout does, not with the database schema.
const _format = 'lightnovel-epub-hub';
const _version = 1;

const _manifestName = 'manifest.json';
const _dbName = 'app.db';
const _libraryPrefix = 'library/';

/// Why an archive cannot be imported or an import step cannot run; the
/// message is shown to the user as is.
class TransferException implements Exception {
  final String message;

  /// True when the request was fine but the service is not in a state to
  /// run it, such as a download in progress.
  final bool conflict;

  /// True when the upload is larger than the service accepts.
  final bool tooLarge;

  const TransferException(
    this.message, {
    this.conflict = false,
    this.tooLarge = false,
  });

  @override
  String toString() => message;
}

/// What the user is told about an upload over [limit] bytes.
String uploadTooLargeMessage(int limit) {
  final size = limit >= 1 << 30
      ? '${(limit / (1 << 30)).toStringAsFixed(1)} GB'
      : limit >= 1 << 20
      ? '${(limit / (1 << 20)).toStringAsFixed(1)} MB'
      : '$limit bytes';
  return '匯入檔超過大小上限（$size）；上限由 IMPORT_MAX_BYTES 設定';
}

/// One-click export and import of the service's data (database always,
/// library files optionally), used to move a library between machines.
///
/// An import replaces the database in place over the shared connection, so
/// every component keeps working without a restart. The database is saved
/// first and can be restored with [undo]; library files are merged, never
/// overwritten, and the ones an import added are removed again by [undo].
class Transfer {
  final Database db;
  final String dataDir;

  /// True while a download job runs; its rows and files would be replaced
  /// under it, so imports wait until it ends.
  final bool Function() busy;

  /// Runs after the database was replaced, to restart work that depends on
  /// its content (the job queue, derived keys, quality analysis).
  final Future<void> Function() afterImport;

  /// Where the library files are; only the files the database records are
  /// exported, since a chosen folder may hold other books.
  final LibraryLocation library;

  /// Largest upload [stage] keeps, in bytes; null sets no limit. An upload
  /// is written to the data folder as it arrives, so without a limit one
  /// request can fill the disk.
  final int? maxUploadBytes;

  bool _working = false;

  Transfer(
    this.db, {
    required this.dataDir,
    required this.busy,
    required this.afterImport,
    LibraryLocation? library,
    this.maxUploadBytes,
  }) : library = library ?? LibraryLocation(dataDir);

  String get libraryDir => library.dir;
  String get _workDir => p.join(dataDir, 'transfer');
  String get _uploadPath => p.join(_workDir, 'upload.zip');
  String get _stagedDbPath => p.join(_workDir, 'staged.db');
  String get _summaryPath => p.join(_workDir, 'staged.json');
  String get _backupPath => p.join(_workDir, 'before-import.db');
  String get _addedPath => p.join(_workDir, 'imported-files.json');
  String get _exportDir => p.join(_workDir, 'export');

  /// What the settings dialog shows: the current library, an archive
  /// waiting for confirmation and whether an import can be undone.
  Future<Map<String, Object?>> state() async {
    final summary = File(_summaryPath);
    final backup = File(_backupPath);
    return {
      'library': await _libraryStats(),
      'staged': summary.existsSync()
          ? jsonDecode(summary.readAsStringSync())
          : null,
      'undo': backup.existsSync()
          ? {
              'at': backup.statSync().modified.toUtc().toIso8601String(),
              'addedFiles': _addedFiles().length,
            }
          : null,
    };
  }

  /// Writes an export archive and returns it; the caller streams and then
  /// deletes it. The database is a consistent snapshot even while jobs run.
  Future<File> export({required bool files}) async {
    final dir = Directory(_exportDir)..createSync(recursive: true);
    // Leftovers of exports whose download was interrupted.
    final stale = DateTime.now().subtract(const Duration(hours: 1));
    for (final f in dir.listSync().whereType<File>()) {
      if (f.statSync().modified.isBefore(stale)) f.deleteSync();
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final snapshot = p.join(dir.path, '$stamp.db');
    final zip = p.join(dir.path, '$stamp.zip');
    final source = _databaseFile(db);
    final from = libraryDir;
    if (source == null) {
      // A database without a file has no second connection to copy from.
      db.execute('VACUUM INTO ?', [snapshot]);
    }
    // Copying the database and packing a large library take long enough to
    // hold up every other request, so both run beside the server, on a
    // connection of their own.
    await Isolate.run(
      () => _writeExport(
        source: source,
        snapshot: snapshot,
        zip: zip,
        libraryDir: from,
        files: files,
        createdAt: nowIso(),
      ),
    );
    return File(zip);
  }

  /// Snapshots the database at [source] into [snapshot] (already written
  /// when [source] is null) and packs it into [zip], with the library files
  /// it records when [files] is set. The snapshot is always removed; the
  /// archive too when writing it fails.
  static Future<void> _writeExport({
    required String? source,
    required String snapshot,
    required String zip,
    required String libraryDir,
    required bool files,
    required String createdAt,
  }) async {
    try {
      if (source != null) {
        final live = sqlite3.open(source);
        try {
          live.execute('VACUUM INTO ?', [snapshot]);
        } finally {
          live.close();
        }
      }
      // Counted from the snapshot, so the manifest describes exactly the
      // rows the archive holds.
      final Map<String, Object?> manifest;
      final List<String> library;
      final copy = sqlite3.open(snapshot, mode: OpenMode.readOnly);
      try {
        library = files
            ? _existingFiles(libraryDir, recordedLibraryFiles(copy))
            : const [];
        manifest = {
          'format': _format,
          'version': _version,
          'schema': _userVersion(copy),
          'createdAt': createdAt,
          'counts': _counts(copy),
          'files': files ? _fileStats(libraryDir, library) : null,
        };
      } finally {
        copy.close();
      }
      // EPUBs are already compressed; storing keeps large exports fast.
      final encoder = ZipFileEncoder()
        ..create(zip, level: ZipFileEncoder.store);
      try {
        encoder.addArchiveFile(
          ArchiveFile.string(_manifestName, jsonEncode(manifest)),
        );
        await encoder.addFile(File(snapshot), _dbName);
        for (final rel in library) {
          await encoder.addFile(
            File(p.join(libraryDir, rel)),
            '$_libraryPrefix${p.posix.joinAll(p.split(rel))}',
          );
        }
      } finally {
        await encoder.close();
      }
    } catch (_) {
      _deleteIfExists(zip);
      rethrow;
    } finally {
      _deleteIfExists(snapshot);
    }
  }

  /// Saves an uploaded archive and checks it without changing anything;
  /// returns the summary to confirm. A previous unconfirmed upload is
  /// replaced.
  Future<Map<String, Object?>> stage(Stream<List<int>> body) async {
    _begin();
    try {
      _discardStaged();
      Directory(_workDir).createSync(recursive: true);
      // An aborted upload or a refused archive leaves nothing behind.
      try {
        // Written chunk by chunk, so a broken upload surfaces as its own
        // error rather than as a failure to close the file.
        final out = await File(_uploadPath).open(mode: FileMode.write);
        try {
          var received = 0;
          await for (final chunk in body) {
            received += chunk.length;
            if (maxUploadBytes case final limit? when received > limit) {
              throw TransferException(
                uploadTooLargeMessage(limit),
                tooLarge: true,
              );
            }
            await out.writeFrom(chunk);
          }
        } finally {
          await out.close();
        }
        final summary = _inspect();
        File(_summaryPath).writeAsStringSync(jsonEncode(summary));
        return summary;
      } catch (_) {
        _discardStaged();
        rethrow;
      }
    } finally {
      _working = false;
    }
  }

  /// Drops an uploaded archive that was not applied.
  void cancel() {
    if (_working) throw const TransferException('匯入正在進行', conflict: true);
    _discardStaged();
  }

  /// Applies the staged archive: library files are merged first, then the
  /// database is replaced in one transaction after saving the current one.
  Future<Map<String, Object?>> apply() async {
    if (!File(_summaryPath).existsSync()) {
      throw const TransferException('沒有等待套用的匯入檔', conflict: true);
    }
    final Map<String, Object?> result;
    _begin();
    try {
      _refuseWhileBusy();
      // An archive from an older version migrates on its own copy, so the
      // live database only ever receives rows in the current schema; the
      // paths are checked again in that schema, just before they count.
      _migrateFile(_stagedDbPath, failure: '匯出檔裡的資料庫無法升級到目前的版本');
      final staged = sqlite3.open(_stagedDbPath);
      try {
        _checkRecordedPaths(staged);
      } finally {
        staged.close();
      }
      final added = await _extractLibrary();
      // The previous backup is kept until this import has replaced the
      // data, so a failure leaves the last undo intact.
      final backup = '$_backupPath.new';
      try {
        _deleteIfExists(backup);
        db.execute('VACUUM INTO ?', [backup]);
        _replaceFrom(_stagedDbPath);
      } catch (_) {
        _deleteIfExists(backup);
        _removeLibraryFiles(added.added);
        rethrow;
      }
      // The list of the previous import goes first: after a crash between
      // these steps, an undo that finds no list leaves a few extra files,
      // while one that finds the old list would delete files the restored
      // database records.
      _deleteIfExists(_addedPath);
      File(backup).renameSync(_backupPath);
      File(_addedPath).writeAsStringSync(jsonEncode(added.added));
      _clearJobDirs();
      _discardStaged();
      result = {
        'counts': _counts(db),
        'filesAdded': added.added.length,
        'filesSkipped': added.skipped,
      };
    } finally {
      _working = false;
    }
    await _afterImport();
    return result;
  }

  /// Restores the database saved by the last import and removes the
  /// library files it added.
  Future<Map<String, Object?>> undo() async {
    if (!File(_backupPath).existsSync()) {
      throw const TransferException('沒有可以還原的匯入', conflict: true);
    }
    final Map<String, Object?> result;
    _begin();
    try {
      _refuseWhileBusy();
      // The saved database has the schema of the version that took it; a
      // newer version may have added columns since, so it is migrated on
      // a copy and stays as it was if that fails.
      final restore = '$_backupPath.restore';
      try {
        _deleteIfExists(restore);
        File(_backupPath).copySync(restore);
        _migrateFile(restore, failure: '匯入前的資料庫無法升級到目前的版本');
        _replaceFrom(restore);
      } finally {
        _deleteIfExists(restore);
      }
      final removed = _removeLibraryFiles(_addedFiles());
      _deleteIfExists(_backupPath);
      _deleteIfExists(_addedPath);
      _clearJobDirs();
      result = {'counts': _counts(db), 'filesRemoved': removed};
    } finally {
      _working = false;
    }
    await _afterImport();
    return result;
  }

  /// Runs once [working] is false again, so the job queue, which waits
  /// while an import runs, starts at once. The data is already replaced,
  /// so a failure of the derived steps must not report the import itself
  /// as failed; they run again at the next start.
  Future<void> _afterImport() async {
    try {
      await afterImport();
    } catch (e, st) {
      stderr.writeln('steps after an import failed: $e\n$st');
    }
  }

  /// Brings the database file at [path] to the current schema; [failure]
  /// is the user's message when that is not possible.
  static void _migrateFile(String path, {required String failure}) {
    final Database d;
    try {
      d = sqlite3.open(path);
    } catch (e) {
      stderr.writeln('import: cannot open $path: $e');
      throw TransferException(failure);
    }
    try {
      if (_userVersion(d) > schemaVersion) {
        throw const TransferException('資料庫來自較新的版本，請先更新本服務');
      }
      migrate(d);
    } on TransferException {
      rethrow;
    } catch (e) {
      stderr.writeln('import: cannot migrate $path: $e');
      throw TransferException(failure);
    } finally {
      d.close();
    }
  }

  /// Refuses a database whose `downloads` rows name files outside the
  /// library: the API serves, deletes, moves and exports those paths, so
  /// one crafted row would reach any file the service can read or delete.
  static void _checkRecordedPaths(Database d) {
    final hasTable = d
        .select(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' "
          "AND name = 'downloads'",
        )
        .isNotEmpty;
    if (!hasTable) return;
    for (final r in d.select('SELECT DISTINCT file_path FROM downloads')) {
      final path = r['file_path'];
      if (path is! String || safeLibraryPath(path) == null) {
        throw TransferException('匯出檔的資料庫裡有不安全的檔案路徑：$path');
      }
    }
  }

  void _begin() {
    if (_working) throw const TransferException('匯入正在進行', conflict: true);
    _working = true;
  }

  void _refuseWhileBusy() {
    if (busy()) {
      throw const TransferException('有下載正在進行，請等它完成或取消後再試', conflict: true);
    }
    if (library.moving) {
      throw const TransferException('書庫正在搬移，請等它完成後再試', conflict: true);
    }
    if (library.converting) {
      throw const TransferException('書庫正在轉換字形，請等它完成後再試', conflict: true);
    }
    if (!library.available) {
      throw const TransferException('書庫位置無法使用，請先接上它所在的磁碟', conflict: true);
    }
  }

  /// True while an import is being applied or undone.
  bool get working => _working;

  /// Validates the uploaded archive and extracts its database.
  Map<String, Object?> _inspect() {
    final input = InputFileStream(_uploadPath);
    try {
      final Archive archive;
      try {
        archive = ZipDecoder().decodeStream(input);
      } catch (e) {
        stderr.writeln('import: the upload is not a readable ZIP: $e');
        throw const TransferException('這不是匯出的 ZIP 檔');
      }
      final manifestFile = archive.findFile(_manifestName);
      final dbFile = archive.findFile(_dbName);
      if (manifestFile == null || dbFile == null) {
        throw const TransferException('這不是本服務匯出的檔案');
      }
      final Object? manifest;
      try {
        manifest = jsonDecode(utf8.decode(manifestFile.readBytes()!));
      } catch (e) {
        stderr.writeln('import: the manifest is unreadable: $e');
        throw const TransferException('匯出檔的說明資料損壞');
      }
      if (manifest is! Map<String, Object?> || manifest['format'] != _format) {
        throw const TransferException('這不是本服務匯出的檔案');
      }
      if (manifest['version'] != _version) {
        throw const TransferException('匯出檔的格式版本不支援，請先更新本服務');
      }

      final out = OutputFileStream(_stagedDbPath);
      try {
        dbFile.writeContent(out);
      } finally {
        out.closeSync();
      }
      final staged = _checkedDatabase(_stagedDbPath);
      final Map<String, int> counts;
      final int schema;
      try {
        // Refused before the user confirms; apply checks again.
        _checkRecordedPaths(staged);
        schema = _userVersion(staged);
        counts = _counts(staged);
      } finally {
        staged.close();
      }

      var count = 0, bytes = 0, existing = 0;
      for (final entry in archive) {
        if (!entry.isFile || !entry.name.startsWith(_libraryPrefix)) continue;
        final rel = _libraryPath(entry.name);
        count++;
        bytes += entry.size;
        if (File(p.join(libraryDir, rel)).existsSync()) existing++;
      }
      return {
        'createdAt': manifest['createdAt'],
        'schema': schema,
        'counts': counts,
        'current': _counts(db),
        'files': count == 0
            ? null
            : {'count': count, 'bytes': bytes, 'existing': existing},
        'queued': db
            .select(
              "SELECT COUNT(*) FROM jobs WHERE status IN ('queued','paused')",
            )
            .first
            .columnAt(0),
      };
    } finally {
      input.closeSync();
    }
  }

  /// Opens the extracted database read-only enough to trust it: it must be
  /// SQLite, intact, and not from a newer version of this service.
  Database _checkedDatabase(String path) {
    final staged = sqlite3.open(path);
    try {
      final check = staged.select('PRAGMA quick_check').first.columnAt(0);
      if (check != 'ok') throw FormatException('quick_check: $check');
    } catch (e) {
      stderr.writeln('import: the database in the upload is damaged: $e');
      staged.close();
      throw const TransferException('匯出檔裡的資料庫損壞');
    }
    if (_userVersion(staged) > schemaVersion) {
      staged.close();
      throw const TransferException('匯出檔來自較新的版本，請先更新本服務');
    }
    return staged;
  }

  /// Writes the archive's library files that do not exist yet.
  Future<({List<String> added, int skipped})> _extractLibrary() async {
    final input = InputFileStream(_uploadPath);
    final added = <String>[];
    var skipped = 0;
    try {
      final archive = ZipDecoder().decodeStream(input);
      for (final entry in archive) {
        if (!entry.isFile || !entry.name.startsWith(_libraryPrefix)) continue;
        final rel = _libraryPath(entry.name);
        final target = File(p.join(libraryDir, rel));
        if (target.existsSync()) {
          skipped++;
          continue;
        }
        target.parent.createSync(recursive: true);
        // A partial file never takes the final name, so a failed import
        // leaves nothing that looks like a finished download.
        final part = '${target.path}.part';
        try {
          final out = OutputFileStream(part);
          try {
            entry.writeContent(out);
          } finally {
            out.closeSync();
          }
          File(part).renameSync(target.path);
        } catch (_) {
          _deleteIfExists(part);
          rethrow;
        }
        added.add(rel);
        // Large libraries take a while; let requests in between files.
        await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      // A half-merged library would hold files no database row knows.
      _removeLibraryFiles(added);
      rethrow;
    } finally {
      input.closeSync();
    }
    return (added: added, skipped: skipped);
  }

  /// Deletes library files by relative path, then folders left empty;
  /// returns how many files existed.
  int _removeLibraryFiles(List<String> paths) {
    var removed = 0;
    for (final rel in paths) {
      final path = p.join(libraryDir, rel);
      if (!p.isWithin(libraryDir, path)) continue;
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
        removed++;
      }
    }
    _pruneEmptyParents(paths);
    return removed;
  }

  /// Replaces every table's rows with those of the database at [path] in
  /// one transaction, keeping the shared connection open.
  void _replaceFrom(String path) {
    db.execute('ATTACH DATABASE ? AS src', [path]);
    try {
      final srcTables = {
        for (final r in db.select(
          "SELECT name FROM src.sqlite_master WHERE type = 'table'",
        ))
          r['name'] as String,
      };
      final tables = [
        for (final r in db.select(
          "SELECT name FROM main.sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        ))
          r['name'] as String,
      ];
      db.execute('BEGIN IMMEDIATE');
      try {
        final own = _installationRows();
        for (final table in tables) {
          db.execute('DELETE FROM main."$table"');
          if (!srcTables.contains(table)) continue;
          // Named columns, so a table whose columns were added in another
          // order still lines up.
          final columns = [
            for (final c in db.select('PRAGMA main.table_info("$table")'))
              '"${c['name']}"',
          ].join(', ');
          db.execute(
            'INSERT INTO main."$table" ($columns) '
            'SELECT $columns FROM src."$table"',
          );
        }
        // AUTOINCREMENT counters, so new jobs never reuse an imported id.
        if (srcTables.contains('sqlite_sequence')) {
          db.execute('DELETE FROM main.sqlite_sequence');
          db.execute(
            'INSERT INTO main.sqlite_sequence SELECT * FROM src.sqlite_sequence',
          );
        }
        _restoreInstallationRows(own);
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    } finally {
      db.execute('DETACH DATABASE src');
    }
  }

  static final _installationKeys = [
    for (final _ in AppUpdater.installationKeys) '?',
  ].join(', ');

  /// This installation's values of [AppUpdater.installationKeys], read
  /// before the rows are replaced.
  Map<String, String> _installationRows() => {
    for (final r in db.select(
      'SELECT key, value FROM main.kv WHERE key IN ($_installationKeys)',
      AppUpdater.installationKeys,
    ))
      r['key'] as String: r['value'] as String,
  };

  /// Puts [own] back in place of whatever the other database held under
  /// those keys.
  void _restoreInstallationRows(Map<String, String> own) {
    db.execute(
      'DELETE FROM main.kv WHERE key IN ($_installationKeys)',
      AppUpdater.installationKeys,
    );
    for (final MapEntry(:key, :value) in own.entries) {
      kvSet(db, key, value);
    }
  }

  /// Job folders are named by job id, which now belongs to other jobs.
  void _clearJobDirs() {
    final jobs = Directory(p.join(dataDir, 'jobs'));
    if (!jobs.existsSync()) return;
    for (final entry in jobs.listSync()) {
      entry.deleteSync(recursive: true);
    }
  }

  void _discardStaged() {
    for (final path in [_uploadPath, _stagedDbPath, _summaryPath]) {
      _deleteIfExists(path);
    }
  }

  List<String> _addedFiles() {
    final file = File(_addedPath);
    if (!file.existsSync()) return const [];
    return [
      for (final rel in jsonDecode(file.readAsStringSync()) as List) '$rel',
    ];
  }

  /// Library-relative path of an archive entry; refuses anything that
  /// would land outside the library or is not an EPUB.
  String _libraryPath(String name) {
    final rel = safeLibraryPath(name.substring(_libraryPrefix.length));
    if (rel == null) throw TransferException('匯出檔裡有不安全的檔名：$name');
    return rel;
  }

  /// The file behind [d]'s main database, or null for one in memory.
  static String? _databaseFile(Database d) {
    final file =
        d
                .select('PRAGMA database_list')
                .firstWhere((r) => r['name'] == 'main')['file']
            as String?;
    return file == null || file.isEmpty ? null : file;
  }

  /// Library files [d] records, as native relative paths. A row that
  /// points outside the library is never exported.
  /// The ones of [paths] that exist under [libraryDir].
  static List<String> _existingFiles(String libraryDir, List<String> paths) => [
    for (final rel in paths)
      if (File(p.join(libraryDir, rel)).existsSync()) rel,
  ];

  static Map<String, int> _fileStats(String libraryDir, List<String> paths) => {
    'count': paths.length,
    'bytes': paths.fold(
      0,
      (sum, rel) => sum + File(p.join(libraryDir, rel)).lengthSync(),
    ),
  };

  /// Count and size of the recorded files that exist. Asking the file
  /// system about every book is slow for a large library or a network
  /// folder, so it runs beside the server.
  Future<Map<String, int>> _libraryStats() {
    final recorded = recordedLibraryFiles(db);
    final from = libraryDir;
    return Isolate.run(() => _fileStats(from, _existingFiles(from, recorded)));
  }

  /// Removes the folders of [paths] left empty, never the library root or
  /// folders the library did not create.
  void _pruneEmptyParents(List<String> paths) {
    for (final rel in paths) {
      pruneEmptyParents(p.dirname(p.join(libraryDir, rel)), libraryDir);
    }
  }

  static void _deleteIfExists(String path) {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  }

  static int _userVersion(Database d) =>
      d.select('PRAGMA user_version').first.columnAt(0) as int;

  /// Rows the user would miss after a move, shown before an import is
  /// applied. Tables an older schema lacks count as empty.
  static Map<String, int> _counts(Database d) {
    final tables = {
      for (final r in d.select(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ))
        r['name'] as String,
    };
    int count(String table) => tables.contains(table)
        ? d.select('SELECT COUNT(*) FROM "$table"').first.columnAt(0) as int
        : 0;
    return {
      'follows': count('follows'),
      'downloads': count('downloads'),
      'books': count('books'),
      'links': count('work_links') + count('volume_links'),
    };
  }
}
