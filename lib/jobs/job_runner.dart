import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../catalog/web_novel.dart';
import '../db.dart';
import '../engines/protocol.dart';
import '../epub/quality.dart';
import '../library/download_record.dart';
import '../library/location.dart';
import '../library/placement.dart';
import '../sources/sources.dart';
import 'job_protocol.dart';
import 'job_status.dart';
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

/// Why a running job is being stopped before its end.
enum _Stop {
  /// Ends as cancelled.
  cancel,

  /// Ends as paused; it waits until resumed.
  pause,

  /// Goes back to the head of the queue, as after a restart (the whole queue
  /// was paused).
  requeue,
}

/// A started job process.
class _Running {
  final int id;
  Process? process;
  _Stop? stop;
  _Running(this.id);
}

/// Persistent FIFO queue that runs at most one job per source at a time.
///
/// One per source is deliberate: engines rate-limit per process and the
/// sites throttle aggressively, so parallel jobs on one site would only slow
/// each other down, while different sites do not interfere.
///
/// Jobs can be paused one by one (status `paused`, skipped by the queue
/// until resumed) and the whole queue can be paused (nothing starts). Both
/// outlast a restart. A stopped job resumes with the volumes it has not
/// stored yet, so the volume it was downloading starts over.
class JobRunner {
  static const _queuePausedKey = 'jobs.paused';

  final Database db;
  final String dataDir;
  final JobCommand command;

  /// Engine directory for a source; null when no engine serves it.
  final String? Function(String source) engineDir;
  final Duration keepJobDirs;

  /// Told how each job that ran to its end went (null error for success,
  /// else the failure with the engine's code); cancelled jobs say nothing
  /// about the site.
  final void Function(String source, EngineException? error)? onFinished;

  /// Where finished files go; jobs wait while it is unavailable or moving.
  final LibraryLocation library;

  /// How often a held queue looks again: one whose library is unavailable,
  /// or that [canStart] holds.
  final Duration heldRetry;

  /// How long a download may print nothing before it counts as hung. Well
  /// beyond the longest silence of a working engine (a rate-limit wait of a
  /// few minutes); a job ended by it can be retried.
  final Duration downloadIdleTimeout;

  /// Whether jobs may start now. The server holds the queue while an import
  /// replaces the database and job directories under it.
  bool Function() canStart = _always;

  final Map<String, _Running> _running = {};
  Timer? _retryHeld;
  bool _shutDown = false;

  JobRunner(
    this.db, {
    required this.dataDir,
    required this.command,
    required this.engineDir,
    this.keepJobDirs = const Duration(days: 7),
    this.onFinished,
    LibraryLocation? library,
    this.heldRetry = const Duration(seconds: 30),
    this.downloadIdleTimeout = const Duration(minutes: 30),
  }) : library = library ?? LibraryLocation(dataDir);

  static bool _always() => true;

  String get libraryDir => library.dir;
  String jobDir(int id) => p.join(dataDir, 'jobs', '$id');
  String logPath(int id) => p.join(jobDir(id), 'job.log');

  /// Re-queues jobs interrupted by a restart and starts processing.
  void start() {
    // The interrupted job resumes before anything the user queued after it.
    for (final r in db.select("SELECT id FROM jobs WHERE status = 'running'")) {
      _settle(r['id'] as int, 'queued');
    }
    _cleanupOldJobDirs();
    _pump();
  }

  /// Whether the whole queue is paused.
  bool get queuePaused => kvGet(db, _queuePausedKey) != null;

  /// Pauses the whole queue: running jobs stop and go back to the head of
  /// the queue, and nothing starts until [resumeQueue].
  void pauseQueue() {
    kvSet(db, _queuePausedKey, '1');
    for (final r in _running.values) {
      _stop(r, _Stop.requeue);
    }
  }

  /// Ends every running job process before the server exits, and starts
  /// nothing more. Outside a container nothing else would end them: they
  /// would go on downloading and collide with the same jobs when the next
  /// start resumes them. The jobs go back to the head of the queue, as
  /// after any restart.
  void shutdown() {
    _shutDown = true;
    _retryHeld?.cancel();
    for (final r in _running.values) {
      _stop(r, _Stop.requeue);
    }
  }

  /// Lets the queue run again; jobs paused one by one stay paused.
  void resumeQueue() {
    kvDelete(db, _queuePausedKey);
    _pump();
  }

  /// Pauses a queued or running job; returns false when it is neither.
  bool pause(int id) {
    for (final r in _running.values) {
      if (r.id != id) continue;
      _stop(r, _Stop.pause);
      return true;
    }
    return db.select(
      "UPDATE jobs SET status = 'paused' "
      "WHERE id = ? AND status = 'queued' RETURNING id",
      [id],
    ).isNotEmpty;
  }

  /// Puts a paused job back in the queue at its old place; returns false when
  /// it is not paused.
  bool resumeJob(int id) {
    final changed = db.select(
      "UPDATE jobs SET status = 'queued' "
      "WHERE id = ? AND status = 'paused' RETURNING id",
      [id],
    );
    if (changed.isEmpty) return false;
    _pump();
    return true;
  }

  /// Resumes the queue and every paused job; returns how many jobs were
  /// paused.
  int resumeAll() {
    final n = db
        .select(
          "UPDATE jobs SET status = 'queued' WHERE status = 'paused' "
          'RETURNING id',
        )
        .length;
    resumeQueue();
    return n;
  }

  void _stop(_Running running, _Stop stop) {
    // A cancel wins over a pause that has not taken effect yet.
    if (running.stop == _Stop.cancel) return;
    // So does a pause the user asked for over the queue stopping: the job
    // must not run again by itself once the queue goes on.
    if (running.stop == _Stop.pause && stop == _Stop.requeue) return;
    running.stop = stop;
    if (running.process case final process?) killTree(process);
  }

  /// Moves a job that is no longer running to [status] ('queued' puts it at
  /// the head of the queue). Progress falls back to the stored volumes,
  /// since the volume it was downloading starts over.
  void _settle(int id, String status) {
    final stored = _storedChapters(id);
    db.execute(
      "UPDATE jobs SET status = ?, current_label = '', progress_base = ?, "
      'progress_done = ?, queue_pos = CASE WHEN ? THEN '
      "(SELECT COALESCE(MIN(queue_pos), 0) - 1 FROM jobs WHERE status = 'queued') "
      'ELSE queue_pos END WHERE id = ?',
      [status, stored, stored, status == 'queued' ? 1 : 0, id],
    );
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
    "AND status IN ${JobStatus.activeSql}",
    [source, bookId],
  ).isNotEmpty;

  /// Returns false when the job is not queued, running or paused.
  bool cancel(int id) {
    for (final r in _running.values) {
      if (r.id != id) continue;
      _stop(r, _Stop.cancel);
      return true;
    }
    final changed = db.select(
      "UPDATE jobs SET status = 'cancelled', finished_at = ? "
      "WHERE id = ? AND status IN ('queued','paused') RETURNING id",
      [nowIso(), id],
    );
    return changed.isNotEmpty;
  }

  /// Deletes a finished job record and its work directory.
  bool delete(int id) {
    final rows = db.select(
      "DELETE FROM jobs WHERE id = ? AND status IN ${JobStatus.finishedSql} "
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
          "SELECT id, status FROM jobs WHERE status IN ${JobStatus.finishedSql}",
        )
        .where((r) => statuses.contains(r['status']))
        .map((r) => r['id'] as int)
        .toList();
    return ids.where(delete).length;
  }

  /// Cancels the running jobs and everything queued or paused; returns how
  /// many.
  int cancelAll() {
    final ids = db
        .select("SELECT id FROM jobs WHERE status IN ${JobStatus.activeSql}")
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
  void resume() => _pump();

  void _pump() {
    final queued = db.select(
      "SELECT * FROM jobs WHERE status = 'queued' ORDER BY queue_pos, id",
    );
    if (queued.isEmpty || queuePaused || _shutDown) return;
    // A library on a drive that is not plugged in, or an import in progress:
    // keep the queue and look again shortly. A move ends with resume().
    if (!library.ready || !canStart()) {
      if (!library.moving) {
        _retryHeld ??= Timer(heldRetry, () {
          _retryHeld = null;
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
    IOSink? log;
    // Set once the job's final status is written; later steps only tidy up.
    var settled = false;
    try {
      final dir = Directory(jobDir(id))..createSync(recursive: true);
      log = File(logPath(id)).openWrite(mode: FileMode.append);
      final engine = engineDir(source);
      if (engine == null) {
        await _closeLog(log);
        log = null;
        _fail(id, '沒有可用的下載引擎：$source');
        settled = true;
        return;
      }
      // A job interrupted by a restart resumes with the volumes it has not
      // stored yet. A merged file only exists once every volume is in, so a
      // merged job starts over.
      final merge = row['merge'] == 1;
      final finished = merge ? const <String>{} : _storedVolumes(id);
      final volumes = [
        for (final v
            in (jsonDecode(row['volumes_json'] as String) as List)
                .cast<String>())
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
      // The engine's code for [error] (a rate limit), passed on by the job.
      String? errorCode;
      // A result the server could not handle (a full disk, a library file
      // held open by a reader); unlike [error] it says nothing about the site.
      String? failure;
      var missingImages = earlierMissing;
      if (finished.isNotEmpty) {
        log.writeln('resuming: ${finished.length} volume(s) already stored');
      }

      if (volumes.isNotEmpty) {
        final Process process;
        try {
          process = await Process.start(command.executable, [
            ...command.leadingArgs,
            specFile.path,
          ]);
        } on ProcessException catch (e) {
          throw StateError('無法啟動下載行程：${e.message}');
        }
        running.process = process;
        if (running.stop != null) killTree(process);
        final jobLog = log;
        void handle(Map<String, Object?> event) {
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
              final reported = EngineException.fromJson(event);
              if (event['local'] == true) {
                failure = reported?.message;
              } else {
                error = reported?.message;
                errorCode = reported?.code;
              }
          }
        }

        // A download that prints nothing for this long hangs: nothing else
        // would end it, and its source's queue would wait behind it.
        Timer? idle;
        void alive() {
          idle?.cancel();
          idle = Timer(downloadIdleTimeout, () {
            failure ??=
                '下載超過 ${downloadIdleTimeout.inMinutes} 分鐘沒有任何輸出，已停止；可以重試';
            jobLog.writeln('no output for $downloadIdleTimeout: ended');
            killTree(process);
          });
        }

        alive();

        final stdoutDone = process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .forEach((line) {
              alive();
              if (!line.startsWith(eventPrefix)) {
                jobLog.writeln(line);
                return;
              }
              // After a failure the job is ending; later files stay out of
              // the library rather than land half recorded.
              if (failure != null) return;
              try {
                handle(
                  jsonDecode(line.substring(eventPrefix.length))
                      as Map<String, Object?>,
                );
              } catch (e, st) {
                failure = '無法處理下載結果：${errorText(e)}';
                jobLog.writeln('$e\n$st');
                killTree(process);
              }
            });
        final stderrDone = process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .forEach((text) {
              alive();
              jobLog.write(text);
            });
        try {
          // Waiting on all three at once keeps an error of either stream
          // from going unhandled while the process still runs.
          final results = await Future.wait<Object?>([
            process.exitCode,
            stdoutDone,
            stderrDone,
          ]);
          final exitCode = results.first as int;
          if (exitCode != 0 && error == null && running.stop == null) {
            error = '下載行程異常結束（exit $exitCode）';
          }
        } finally {
          idle?.cancel();
          running.process = null;
        }
      }
      if (running.stop case _Stop.pause || _Stop.requeue) {
        final paused = running.stop == _Stop.pause;
        log.writeln(paused ? 'paused' : 'stopped: the queue was paused');
        await _closeLog(log);
        log = null;
        _settle(id, paused ? 'paused' : 'queued');
        settled = true;
        return;
      }
      await _closeLog(log);
      log = null;
      final producedFiles =
          db.select(
                'SELECT COUNT(DISTINCT file_path) n FROM downloads WHERE job_id = ?',
                [id],
              ).first['n']
              as int;

      final status = running.stop == _Stop.cancel
          ? 'cancelled'
          : failure != null || error != null
          ? 'failed'
          : 'done';
      final message = switch (status) {
        'done' when missingImages > 0 =>
          '已完成，產生 $producedFiles 個檔案；$missingImages 張插圖下載失敗',
        'done' => '已完成，產生 $producedFiles 個檔案',
        'cancelled' => '已取消',
        _ => failure ?? error ?? '',
      };
      db.execute(
        'UPDATE jobs SET status = ?, message = ?, finished_at = ?, '
        'missing_images = ? WHERE id = ?',
        [status, message, nowIso(), missingImages, id],
      );
      settled = true;
      if (status != 'cancelled' && failure == null) {
        onFinished?.call(
          source,
          error == null ? null : EngineException(error!, code: errorCode),
        );
      }
      if (status == 'done') _clearStage(dir);
    } catch (e, st) {
      // Anything unexpected ends this job only: an error escaping here would
      // either requeue the same job forever or end the server.
      stderr.writeln('job $id: $e\n$st');
      if (running.process case final process?) {
        try {
          killTree(process);
        } catch (_) {
          // The process may already be gone.
        }
        running.process = null;
      }
      if (log != null) {
        try {
          log.writeln('$e\n$st');
        } catch (_) {
          // The log itself may be what failed.
        }
        await _closeLog(log);
      }
      if (!settled) {
        try {
          _fail(id, '下載任務發生錯誤：${errorText(e)}');
        } catch (e2) {
          stderr.writeln('job $id: cannot record the failure: $e2');
        }
      }
    }
  }

  void _fail(int id, String message) => db.execute(
    "UPDATE jobs SET status = 'failed', message = ?, finished_at = ? "
    'WHERE id = ?',
    [message, nowIso(), id],
  );

  /// Closes a job log; a log that cannot be written must not fail the job.
  static Future<void> _closeLog(IOSink log) async {
    try {
      await log.close();
    } catch (e) {
      stderr.writeln('cannot write a job log: $e');
    }
  }

  /// Empties a finished job's stage directory, where the engine kept its
  /// cache and the EPUBs now in the library, but keeps the engine's own log
  /// files for as long as the job directory lives.
  static void _clearStage(Directory jobDir) {
    final stage = Directory(p.join(jobDir.path, 'stage'));
    try {
      if (!stage.existsSync()) return;
      for (final entry in stage.listSync()) {
        if (entry is File && entry.path.endsWith('.log')) continue;
        entry.deleteSync(recursive: true);
      }
    } on FileSystemException catch (e) {
      // Old job directories are removed later anyway.
      stderr.writeln('cannot clear ${stage.path}: $e');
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
    final stored = quality == null
        ? (editions: const <Edition>[], inferred: false)
        : storedEditions(
            quality,
            webNovel: isWebNovel(db, spec.source, spec.bookId),
          );
    final editionCodes = stored.editions.map((e) => e.code).join(',');
    final path = placeLibraryFile(
      db,
      libraryDir: libraryDir,
      desired: event['path'] as String,
      identity: FileIdentity(
        source: spec.source,
        bookId: spec.bookId,
        variant: variant,
        editions: editionCodes,
        merged: merged,
        volumeKeys: {for (final v in volumes) v['key'] as String},
      ),
      label: placementLabel(
        stored.editions,
        sources[spec.source]?.label ?? spec.source,
      ),
    );
    final target = File(p.join(libraryDir, path));
    target.parent.createSync(recursive: true);
    _move(File(event['staged'] as String), target);
    final bookTitle =
        db.select('SELECT book_title FROM jobs WHERE id = ?', [
              jobId,
            ]).first['book_title']
            as String;
    // A re-download of the same file replaces the old records.
    replaceDownloadRecords(db, path, target.lengthSync(), [
      for (final v in volumes)
        DownloadRecord(
          source: spec.source,
          bookId: spec.bookId,
          bookTitle: bookTitle,
          volumeName: v['name'] as String,
          volumeKey: v['key'] as String,
          chapterCount: v['chapterCount'] as int,
          variant: variant,
          merged: merged,
          jobId: jobId,
          editions: editionCodes,
          editionInferred: stored.inferred,
          sources: encodeSources(quality?.sources ?? const []),
          images: quality?.images,
          missingImages: quality?.missingImages,
        ),
    ]);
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
        "SELECT 1 FROM jobs WHERE id = ? AND status IN ${JobStatus.activeSql}",
        [id],
      );
      if (active.isEmpty && dir.statSync().modified.isBefore(cutoff)) {
        dir.deleteSync(recursive: true);
      }
    }
  }
}
