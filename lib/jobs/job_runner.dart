import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../epub/quality.dart';
import 'job_protocol.dart';

/// How to start the job process: the compiled `job` executable in production,
/// or `dart run bin/job.dart` during development.
class JobCommand {
  final String executable;
  final List<String> leadingArgs;
  const JobCommand(this.executable, [this.leadingArgs = const []]);
}

class NewJob {
  final int bookId;
  final String bookTitle;
  final List<String> volumes;
  final bool merge;
  final bool traditional;
  final String origin;

  const NewJob({
    required this.bookId,
    required this.bookTitle,
    required this.volumes,
    required this.merge,
    required this.traditional,
    this.origin = 'manual',
  });
}

/// Persistent FIFO queue that runs one job process at a time.
///
/// One at a time is deliberate: upstream rate-limits per process and the site
/// throttles aggressively, so parallel jobs would only slow each other down.
class JobRunner {
  final Database db;
  final String dataDir;
  final JobCommand command;
  final Duration keepJobDirs;

  Process? _process;
  int? _runningId;
  bool _cancelRequested = false;
  bool _pumping = false;

  JobRunner(
    this.db, {
    required this.dataDir,
    required this.command,
    this.keepJobDirs = const Duration(days: 7),
  });

  String get libraryDir => p.join(dataDir, 'library');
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
      'INSERT INTO jobs (book_id, book_title, volumes_json, merge, '
      'traditional, origin, created_at, queue_pos) VALUES (?, ?, ?, ?, ?, ?, ?, '
      '(SELECT COALESCE(MAX(queue_pos), 0) + 1 FROM jobs))',
      [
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

  bool hasPendingForBook(int bookId) => db.select(
    "SELECT 1 FROM jobs WHERE book_id = ? AND status IN ('queued','running')",
    [bookId],
  ).isNotEmpty;

  /// Returns false when the job is not queued or running.
  bool cancel(int id) {
    if (_runningId == id) {
      _cancelRequested = true;
      _process?.kill();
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
      bookId: row['book_id'] as int,
      bookTitle: row['book_title'] as String,
      volumes: remaining,
      merge: merge && remaining.length > 1,
      traditional: row['traditional'] == 1,
      origin: row['origin'] as String,
    );
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (true) {
        final next = db.select(
          "SELECT * FROM jobs WHERE status = 'queued' "
          'ORDER BY queue_pos, id LIMIT 1',
        );
        if (next.isEmpty) break;
        await _runJob(next.first);
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _runJob(Row row) async {
    final id = row['id'] as int;
    final dir = Directory(jobDir(id))..createSync(recursive: true);
    final log = File(logPath(id)).openWrite(mode: FileMode.append);
    final spec = JobSpec(
      bookId: row['book_id'] as int,
      volumes: (jsonDecode(row['volumes_json'] as String) as List)
          .cast<String>(),
      merge: row['merge'] == 1,
      traditional: row['traditional'] == 1,
      workDir: dir.path,
      libraryDir: libraryDir,
    );
    final specFile = File(p.join(dir.path, 'spec.json'))
      ..writeAsStringSync(jsonEncode(spec.toJson()));

    db.execute(
      "UPDATE jobs SET status = 'running', started_at = ?, message = '' WHERE id = ?",
      [nowIso(), id],
    );
    _runningId = id;
    _cancelRequested = false;
    String? error;
    var producedFiles = 0;
    var missingImages = 0;

    try {
      final process = await Process.start(command.executable, [
        ...command.leadingArgs,
        specFile.path,
      ]);
      _process = process;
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
                  [event['chapters'], event['bookTitle'], id],
                );
              case 'label':
                db.execute('UPDATE jobs SET current_label = ? WHERE id = ?', [
                  event['label'],
                  id,
                ]);
              case 'progress':
                db.execute('UPDATE jobs SET progress_done = ? WHERE id = ?', [
                  event['done'],
                  id,
                ]);
              case 'file':
                producedFiles++;
                missingImages += _recordDownload(id, spec, event);
              case 'error':
                error = event['message'] as String?;
            }
          });
      final stderrDone = process.stderr
          .transform(utf8.decoder)
          .forEach(log.write);
      final exitCode = await process.exitCode;
      await Future.wait([stdoutDone, stderrDone]);
      if (exitCode != 0 && error == null && !_cancelRequested) {
        error = '下載程序異常結束（exit $exitCode）';
      }
    } catch (e) {
      error = '無法啟動下載程序：$e';
    } finally {
      _process = null;
      _runningId = null;
      await log.close();
    }

    final status = _cancelRequested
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
    final stage = Directory(p.join(dir.path, 'stage'));
    if (status == 'done' && stage.existsSync()) {
      // Keep only the logs; the EPUBs already live in the library.
      for (final f in stage.listSync(recursive: true).whereType<File>()) {
        if (f.path.endsWith('.epub')) f.deleteSync();
      }
    }
  }

  /// Records a produced file; returns its number of missing images.
  int _recordDownload(int jobId, JobSpec spec, Map<String, Object?> event) {
    final path = event['path'] as String;
    final qualityJson = event['quality'] as Map<String, Object?>?;
    final quality = qualityJson == null
        ? null
        : VolumeQuality.fromJson(qualityJson);
    final variant = event['variant'] as String;
    final merged = event['merged'] == true;
    final volumes = (event['volumes'] as List).cast<Map<String, Object?>>();
    db.execute('BEGIN');
    try {
      // A re-download of the same file replaces the old records.
      db.execute('DELETE FROM downloads WHERE file_path = ?', [path]);
      for (final v in volumes) {
        db.execute(
          'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
          'chapter_count, variant, merged, file_path, file_size, job_id, created_at, '
          'editions, sources, images, missing_images) '
          'VALUES (?, (SELECT book_title FROM jobs WHERE id = ?), '
          '?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            spec.bookId,
            jobId,
            v['name'],
            v['key'],
            v['chapterCount'],
            variant,
            merged ? 1 : 0,
            path,
            event['size'],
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
