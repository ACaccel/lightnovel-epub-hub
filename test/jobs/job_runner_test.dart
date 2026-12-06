import 'dart:convert';
import 'dart:io';

import 'package:bili_novel_server/db.dart';
import 'package:bili_novel_server/jobs/job_runner.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Directory dataDir;
  late JobRunner runner;

  // Inserts a job row directly so no job process is started.
  int addJob(String status, List<String> volumes, {bool merge = false}) {
    db.execute(
      'INSERT INTO jobs (book_id, book_title, volumes_json, merge, '
      'traditional, origin, status, created_at) VALUES (1, ?, ?, ?, 1, ?, ?, ?)',
      ['书', jsonEncode(volumes), merge ? 1 : 0, 'manual', status, nowIso()],
    );
    return db.lastInsertRowId;
  }

  void addDownload(int jobId, String volume) => db.execute(
    'INSERT INTO downloads (book_id, book_title, volume_name, volume_key, '
    'chapter_count, variant, file_path, job_id, created_at) '
    "VALUES (1, '书', ?, 'k', 1, 'tw', ?, ?, ?)",
    [volume, '书/$volume.epub', jobId, nowIso()],
  );

  setUp(() {
    db = openMemoryDatabase();
    dataDir = Directory.systemTemp.createTempSync('runner_test');
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: const JobCommand('false'),
    );
  });

  tearDown(() {
    db.close();
    dataDir.deleteSync(recursive: true);
  });

  List<int> queueOrder() => [
    for (final r in db.select(
      "SELECT id FROM jobs WHERE status = 'queued' ORDER BY queue_pos, id",
    ))
      r['id'] as int,
  ];

  test('reorder puts queued jobs in the given order', () {
    addJob('running', ['a']);
    final a = addJob('queued', ['a']);
    final b = addJob('queued', ['a']);
    final c = addJob('queued', ['a']);
    runner.reorder([c, a, b]);
    expect(queueOrder(), [c, a, b]);
    runner.reorder([b, c, a]);
    expect(queueOrder(), [b, c, a]);
  });

  test('reorder tolerates a stale list', () {
    final done = addJob('done', ['a']);
    final a = addJob('queued', ['a']);
    final b = addJob('queued', ['a']);
    final added = addJob('queued', ['a']);
    // [done] finished and [added] arrived after the client loaded the list.
    runner.reorder([b, done, 999, a, b]);
    expect(queueOrder(), [b, a, added]);
  });

  test('clearFinished removes only the given finished statuses', () {
    final done = addJob('done', ['a']);
    final failed = addJob('failed', ['a']);
    final cancelled = addJob('cancelled', ['a']);
    final queued = addJob('queued', ['a']);
    Directory(runner.jobDir(failed)).createSync(recursive: true);

    expect(runner.clearFinished({'failed', 'cancelled', 'queued'}), 2);
    final left = db.select('SELECT id FROM jobs').map((r) => r['id']).toSet();
    expect(left, {done, queued});
    expect(left.contains(cancelled), isFalse);
    expect(Directory(runner.jobDir(failed)).existsSync(), isFalse);
  });

  test('retryOf keeps only the volumes the job did not finish', () {
    final id = addJob('failed', ['v1', 'v2', 'v3']);
    addDownload(id, 'v1');

    final retry = runner.retryOf(id)!;
    expect(retry.volumes, ['v2', 'v3']);
    expect(retry.traditional, isTrue);
  });

  test('retryOf redoes every volume of a merged job', () {
    final id = addJob('cancelled', ['v1', 'v2'], merge: true);
    addDownload(id, 'v1');
    final retry = runner.retryOf(id)!;
    expect(retry.volumes, ['v1', 'v2']);
    expect(retry.merge, isTrue);
  });

  test('retryOf returns null for done jobs or nothing left', () {
    expect(runner.retryOf(addJob('done', ['v1'])), isNull);
    final id = addJob('failed', ['v1']);
    addDownload(id, 'v1');
    expect(runner.retryOf(id), isNull);
  });
}
