import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../epub/quality.dart';
import '../library/location.dart';
import '../library/placement.dart';
import '../sources/sources.dart';
import 'job_protocol.dart';
import 'process_tree.dart';

/// How to start the job process: the compiled `job` executable in production,
/// or `dart run bin/job.dart` during development.
class JobCommand {
  final String executable;
  final List<String> leadingArgs;
  const JobCommand(this.executable, [this.leadingArgs = const []]);
}

class NewJob {
  final String source;
  final int bookId;
  final String bookTitle;
  final List<String> volumes;
  final bool merge;
  final bool traditional;
  final String origin;

  const NewJob({
    required this.source,
    required this.bookId,
    required this.bookTitle,
    required this.volumes,
    required this.merge,
    required this.traditional,
    this.origin = 'manual',
  });
}

/// A started job process.
class _Running {
  final int id;
  Process? process;
  bool cancelRequested = false;
  _Running(this.id);
}

/// Persistent FIFO queue that runs at most one job per source at a time.
///
/// One per source is deliberate: engines rate-limit per process and the
/// sites throttle aggressively, so parallel jobs on one site would only slow
/// each other down, while different sites do not interfere.
class JobRunner {
  final Database db;
  final String dataDir;
  final JobCommand command;

  /// Engine directory for a source; null when no engine serves it.
  final String? Function(String source) engineDir;
  final Duration keepJobDirs;

  /// Told how each job that ran to its end went (null error for success);
  /// cancelled jobs say nothing about the site.
  final void Function(String source, String? error)? onFinished;

  /// Where finished files go; jobs wait while it is unavailable or moving.
  final LibraryLocation library;

  /// How often a queue held for an unavailable library looks again.
  final Duration libraryRetry;

  final Map<String, _Running> _running = {};
  Timer? _waitForLibrary;

  JobRunner(
    this.db, {
    required this.dataDir,
    required this.command,
    required this.engineDir,
    this.keepJobDirs = const Duration(days: 7),
    this.onFinished,
    LibraryLocation? library,
    this.libraryRetry = const Duration(seconds: 30),
  }) : library = library ?? LibraryLocation(dataDir);

  String get libraryDir => library.dir;
  String jobDir(int id) => p.join(dataDir, 'jobs', '$id');
  String logPath(int id) => p.join(jobDir(id), 'job.log');

  /// Re-queues jobs interrupted by a restart and starts processing.
  void start() {
    // The interrupted job resumes before anything the user queued after it.
    db.execute(
      "UPDATE jobs SET status = 'queued', progress_done = 0, current_label = '', "
      "queue_pos = (SELECT COALESCE(MIN(queue_pos), 0) - 1 FROM jobs "
      "WHERE status = 'queued') "
      "WHERE status = 'running'",
    );
    _cleanupOldJobDirs();
    _pump();
  }

  int enqueue(NewJob job) {
    db.execute(
      'INSERT INTO jobs (source, book_id, book_title, volumes_json, merge, '
      'traditional, origin, created_at, queue_pos) VALUES (?, ?, ?, ?, ?, ?, ?, ?, '
      '(SELECT COALESCE(MAX(queue_pos), 0) + 1 FROM jobs))',
      [
        job.source,
        job.bookId,
        job.bookTitle,
        jsonEncode(job.volumes),
        job.merge ? 1 : 0,
        job.traditional ? 1 : 0,
        job.origin,
        nowIso(),
      ],
    );
    final id = db.lastInsertRowId;
    _pump();
    return id;
  }

  /// Puts the queued jobs in the order of [ids]. Ids no longer queued are
  /// ignored and queued jobs missing from [ids] (added meanwhile) keep their
  /// order after the others, so a stale client list never fails.
  void reorder(List<int> ids) {
    final queued = [
      for (final r in db.select(
        "SELECT id, queue_pos FROM jobs WHERE status = 'queued' "
        'ORDER BY queue_pos, id',
      ))
        (id: r['id'] as int, pos: r['queue_pos'] as int),
    ];
    if (queued.isEmpty) return;
    final queuedIds = {for (final q in queued) q.id};
    final wanted = [
      ...{
        for (final id in ids)
          if (queuedIds.contains(id)) id,
      },
    ];
    final order = [
      ...wanted,
      for (final q in queued)
        if (!wanted.contains(q.id)) q.id,
    ];
    // Reusing the lowest existing position keeps the block after the running
    // job and before jobs enqueued later (which take MAX + 1).
    final base = queued.first.pos;
    db.execute('BEGIN');
    try {
      for (var i = 0; i < order.length; i++) {
        db.execute('UPDATE jobs SET queue_pos = ? WHERE id = ?', [
          base + i,
          order[i],
        ]);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Whether a job of [source] is downloading right now.
  bool isBusy(String source) => _running.containsKey(source);

  /// True while any job runs.
  bool get busy => _running.isNotEmpty;

  bool hasPendingForBook(String source, int bookId) => db.select(
    'SELECT 1 FROM jobs WHERE source = ? AND book_id = ? '
    "AND status IN ('queued','running')",
    [source, bookId],
  ).isNotEmpty;

  /// Returns false when the job is not queued or running.
  bool cancel(int id) {
    for (final r in _running.values) {
      if (r.id != id) continue;
      r.cancelRequested = true;
      if (r.process case final process?) killTree(process);
      return true;
    }
    final changed = db.select(
      "UPDATE jobs SET status = 'cancelled', finished_at = ? "
      "WHERE id = ? AND status = 'queued' RETURNING id",
      [nowIso(), id],
    );
    return changed.isNotEmpty;
  }

  /// Deletes a finished job record and its work directory.
  bool delete(int id) {
    final rows = db.select(
      "DELETE FROM jobs WHERE id = ? AND status IN ('done','failed','cancelled') "
      'RETURNING id',
      [id],
    );
    if (rows.isEmpty) return false;
    final dir = Directory(jobDir(id));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    return true;
  }

  /// Deletes every finished job whose status is in [statuses]; returns the
  /// number removed. Downloaded files are not touched.
  int clearFinished(Set<String> statuses) {
    final ids = db
        .select(
          "SELECT id, status FROM jobs WHERE status IN ('done','failed','cancelled')",
        )
        .where((r) => statuses.contains(r['status']))
        .map((r) => r['id'] as int)
        .toList();
    return ids.where(delete).length;
  }

  /// Cancels the running job and everything queued; returns how many.
  int cancelAll() {
    final ids = db
        .select("SELECT id FROM jobs WHERE status IN ('queued','running')")
        .map((r) => r['id'] as int)
        .toList();
    return ids.where(cancel).length;
  }

  /// The job to enqueue to retry a failed or cancelled job, limited to the
  /// volumes it did not finish. Returns null when nothing is left to retry.
  NewJob? retryOf(int id) {
    final rows = db.select(
      "SELECT * FROM jobs WHERE id = ? AND status IN ('failed','cancelled')",
      [id],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final volumes = (jsonDecode(row['volumes_json'] as String) as List)
        .cast<String>();
    final merge = row['merge'] == 1;
    final finished = merge
        ? const <String>{}
        : db
              .select('SELECT volume_name FROM downloads WHERE job_id = ?', [
                id,
              ])
              .map((r) => r['volume_name'] as String)
              .toSet();
    final remaining = volumes.where((v) => !finished.contains(v)).toList();
    if (remaining.isEmpty) return null;
    return NewJob(
      source: row['source'] as String,
      bookId: row['book_id'] as int,
      bookTitle: row['book_title'] as String,
      volumes: remaining,
      merge: merge && remaining.length > 1,
      traditional: row['traditional'] == 1,
      origin: row['origin'] as String,
    );
  }

  /// Starts the next queued job of every source that has none running.
  /// Starts queued jobs that can run now.
  void resume() => _pump();

  void _pump() {
    final queued = db.select(
      "SELECT * FROM jobs WHERE status = 'queued' ORDER BY queue_pos, id",
    );
    if (queued.isEmpty) return;
    // A library on a drive that is not plugged in: keep the queue and look
    // again shortly. A move ends with resume().
    if (!library.ready) {
      if (!library.moving) {
        _waitForLibrary ??= Timer(libraryRetry, () {
          _waitForLibrary = null;
          _pump();
        });
      }
      return;
    }
    for (final row in queued) {
      final source = row['source'] as String;
      if (_running.containsKey(source)) continue;
      final running = _running[source] = _Running(row['id'] as int);
      unawaited(
        _runJob(row, running).whenComplete(() {
          _running.remove(source);
          _pump();
        }),
      );
    }
  }

  Future<void> _runJob(Row row, _Running running) async {
    final id = row['id'] as int;
    final source = row['source'] as String;
    final dir = Directory(jobDir(id))..createSync(recursive: true);
    final log = File(logPath(id)).openWrite(mode: FileMode.append);
    final engine = engineDir(source);
    if (engine == null) {
      await log.close();
      db.execute(
        "UPDATE jobs SET status = 'failed', message = ?, finished_at = ? "
        'WHERE id = ?',
        ['沒有可用的下載引擎：$source', nowIso(), id],
      );
      return;
    }
    // A job interrupted by a restart resumes with the volumes it has not
    // stored yet. A merged file only exists once every volume is in, so a
    // merged job starts over.
    final merge = row['merge'] == 1;
    final finished = merge ? const <String>{} : _storedVolumes(id);
    final volumes = [
      for (final v
          in (jsonDecode(row['volumes_json'] as String) as List).cast<String>())
        if (!finished.contains(v)) v,
    ];
    final earlierMissing = merge ? 0 : _storedMissingImages(id);
    final base = merge ? 0 : _storedChapters(id);
    final spec = JobSpec(
      source: source,
      bookId: row['book_id'] as int,
      bookTitle: row['book_title'] as String,
      volumes: volumes,
      merge: merge,
      traditional: row['traditional'] == 1,
      engineDir: engine,
      workDir: dir.path,
    );
    final specFile = File(p.join(dir.path, 'spec.json'))
      ..writeAsStringSync(jsonEncode(spec.toJson()));

    db.execute(
      "UPDATE jobs SET status = 'running', started_at = ?, message = '', "
      'progress_base = ?, progress_done = ?, progress_total = 0 WHERE id = ?',
      [nowIso(), base, base, id],
    );
    String? error;
    var missingImages = earlierMissing;
    if (finished.isNotEmpty) {
      log.writeln('resuming: ${finished.length} volume(s) already stored');
    }

    if (volumes.isNotEmpty) {
      try {
        final process = await Process.start(command.executable, [
          ...command.leadingArgs,
          specFile.path,
        ]);
        running.process = process;
        if (running.cancelRequested) killTree(process);
        final stdoutDone = process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .forEach((line) {
              if (!line.startsWith(eventPrefix)) {
                log.writeln(line);
                return;
              }
              final event =
                  jsonDecode(line.substring(eventPrefix.length))
                      as Map<String, Object?>;
              switch (event['type']) {
                case 'total':
                  db.execute(
                    'UPDATE jobs SET progress_total = ?, book_title = ? WHERE id = ?',
                    [base + (event['chapters'] as int), event['bookTitle'], id],
                  );
                case 'label':
                  db.execute('UPDATE jobs SET current_label = ? WHERE id = ?', [
                    event['label'],
                    id,
                  ]);
                case 'progress':
                  db.execute('UPDATE jobs SET progress_done = ? WHERE id = ?', [
                    base + (event['done'] as int),
                    id,
                  ]);
                case 'file':
                  missingImages += _recordDownload(id, spec, event);
                case 'missingImages':
                  missingImages += event['count'] as int? ?? 0;
                case 'error':
                  error = event['message'] as String?;
              }
            });
        final stderrDone = process.stderr
            .transform(utf8.decoder)
            .forEach(log.write);
        final exitCode = await process.exitCode;
        await Future.wait([stdoutDone, stderrDone]);
        if (exitCode != 0 && error == null && !running.cancelRequested) {
          error = '下載程序異常結束（exit $exitCode）';
        }
      } catch (e) {
        error = '無法啟動下載程序：$e';
      } finally {
        running.process = null;
      }
    }
    await log.close();
    final producedFiles =
        db.select(
              'SELECT COUNT(DISTINCT file_path) n FROM downloads WHERE job_id = ?',
              [id],
            ).first['n']
            as int;

    final status = running.cancelRequested
        ? 'cancelled'
        : error != null
        ? 'failed'
        : 'done';
    final message = switch (status) {
      'done' when missingImages > 0 =>
        '已完成，產生 $producedFiles 個檔案；$missingImages 張插圖下載失敗',
      'done' => '已完成，產生 $producedFiles 個檔案',
      'cancelled' => '已取消',
      _ => error ?? '',
    };
    db.execute(
      'UPDATE jobs SET status = ?, message = ?, finished_at = ?, '
      'missing_images = ? WHERE id = ?',
      [status, message, nowIso(), missingImages, id],
    );
    if (status != 'cancelled') onFinished?.call(source, error);
    final stage = Directory(p.join(dir.path, 'stage'));
    if (status == 'done' && stage.existsSync()) {
      // Keep only the logs; the EPUBs already live in the library.
      for (final f in stage.listSync(recursive: true).whereType<File>()) {
        if (f.path.endsWith('.epub')) f.deleteSync();
      }
    }
  }

  /// Volume names this job has already stored in the library.
  Set<String> _storedVolumes(int jobId) => {
    for (final r in db.select(
      'SELECT DISTINCT volume_name FROM downloads WHERE job_id = ?',
      [jobId],
    ))
      r['volume_name'] as String,
  };

  /// Chapters of the volumes this job has already stored.
  int _storedChapters(int jobId) =>
      db.select(
            'SELECT SUM(c) n FROM (SELECT MAX(chapter_count) c '
            'FROM downloads WHERE job_id = ? GROUP BY volume_name)',
            [jobId],
          ).first['n']
          as int? ??
      0;

  /// Missing images in the files this job has already stored.
  int _storedMissingImages(int jobId) =>
      db.select(
            'SELECT SUM(m) n FROM (SELECT MAX(missing_images) m '
            'FROM downloads WHERE job_id = ? GROUP BY file_path)',
            [jobId],
          ).first['n']
          as int? ??
      0;

  /// Moves a produced file into the library and records it; returns its
  /// number of missing images.
  int _recordDownload(int jobId, JobSpec spec, Map<String, Object?> event) {
    final qualityJson = event['quality'] as Map<String, Object?>?;
    final quality = qualityJson == null
        ? null
        : VolumeQuality.fromJson(qualityJson);
    final variant = event['variant'] as String;
    final merged = event['merged'] == true;
    final volumes = (event['volumes'] as List).cast<Map<String, Object?>>();
    final path = placeLibraryFile(
      db,
      libraryDir: libraryDir,
      desired: event['path'] as String,
      identity: FileIdentity(
        source: spec.source,
        bookId: spec.bookId,
        variant: variant,
        editions: quality?.editionCodes ?? '',
        merged: merged,
        volumeKeys: {for (final v in volumes) v['key'] as String},
      ),
      label: placementLabel(
        quality?.editions ?? const [],
        sources[spec.source]?.label ?? spec.source,
      ),
    );
    final target = File(p.join(libraryDir, path));
    target.parent.createSync(recursive: true);
    _move(File(event['staged'] as String), target);
    db.execute('BEGIN');
    try {
      // A re-download of the same file replaces the old records.
      db.execute('DELETE FROM downloads WHERE file_path = ?', [path]);
      for (final v in volumes) {
        db.execute(
          'INSERT INTO downloads (source, book_id, book_title, volume_name, volume_key, '
          'chapter_count, variant, merged, file_path, file_size, job_id, created_at, '
          'editions, sources, images, missing_images) '
          'VALUES (?, ?, (SELECT book_title FROM jobs WHERE id = ?), '
          '?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            spec.source,
            spec.bookId,
            jobId,
            v['name'],
            v['key'],
            v['chapterCount'],
            variant,
            merged ? 1 : 0,
            path,
            target.lengthSync(),
            jobId,
            nowIso(),
            quality?.editionCodes ?? '',
            encodeSources(quality?.sources ?? const []),
            quality?.images,
            quality?.missingImages,
          ],
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return quality?.missingImages ?? 0;
  }

  /// Renames within the data directory; copies when the job directory sits
  /// on another file system.
  static void _move(File from, File to) {
    try {
      from.renameSync(to.path);
    } on FileSystemException {
      final temp = File('${to.path}.part');
      from.copySync(temp.path);
      temp.renameSync(to.path);
      from.deleteSync();
    }
  }

  void _cleanupOldJobDirs() {
    final root = Directory(p.join(dataDir, 'jobs'));
    if (!root.existsSync()) return;
    final cutoff = DateTime.now().subtract(keepJobDirs);
    for (final dir in root.listSync().whereType<Directory>()) {
      final id = int.tryParse(p.basename(dir.path));
      if (id == null) continue;
      final active = db.select(
        "SELECT 1 FROM jobs WHERE id = ? AND status IN ('queued','running')",
        [id],
      );
      if (active.isEmpty && dir.statSync().modified.isBefore(cutoff)) {
        dir.deleteSync(recursive: true);
      }
    }
  }
}
