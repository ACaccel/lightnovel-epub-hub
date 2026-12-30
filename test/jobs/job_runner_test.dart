import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:lightnovel_epub_hub/library/location.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// Command of runners whose jobs have every volume stored already, so no
/// job process starts; a name no system has makes a stray start fail.
const _noJobProcess = JobCommand('no-job-process');

/// Job stand-in. `emit <event> <spec>` reports the event, `copy <to> <spec>`
/// keeps the spec it was given; both then report the job done. `hang <spec>`
/// never ends, nor does `silent <spec>`, which prints nothing. `chatty <spec>`
/// prints for 4 s, on stderr for a wenku8 job and on stdout for others.
const _jobProgram = r'''
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args[0] == 'hang') {
    stdout.add(utf8.encode('@@BNS-EVENT {"type":"total","chapters":5,"bookTitle":"书"}\n'));
    await Future<void>.delayed(const Duration(hours: 1));
  } else if (args[0] == 'silent') {
    await Future<void>.delayed(const Duration(hours: 1));
  } else if (args[0] == 'chatty') {
    final spec = jsonDecode(File(args.last).readAsStringSync()) as Map;
    final sink = spec['source'] == 'wenku8' ? stderr : stdout;
    for (var i = 0; i < 16; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      sink.add(utf8.encode('still working\n'));
      await sink.flush();
    }
  } else if (args[0] == 'emit') {
    stdout.add(utf8.encode('@@BNS-EVENT ${args[1]}\n'));
  } else {
    File(args.last).copySync(args[1]);
  }
  stdout.add(utf8.encode('@@BNS-EVENT {"type":"done"}\n'));
}
''';

void main() {
  late List<String> jobProgram;
  setUpAll(() async => jobProgram = await dartProgram(_jobProgram));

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
      command: _noJobProcess,
      engineDir: (_) => dataDir.path,
    );
  });

  tearDown(() {
    db.close();
    dataDir.deleteSync(recursive: true);
  });

  Row job(int id) => db.select('SELECT * FROM jobs WHERE id = ?', [id]).first;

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

  // Runs a job whose process reports one finished file at [path].
  Future<int> runFileJob({
    String source = 'bilinovel',
    int bookId = 1,
    String editions = 'fan',
    bool fanCredit = false,
  }) async {
    final staged = File(p.join(dataDir.path, 'staged-$source-$editions.epub'))
      ..writeAsStringSync('epub-$source');
    final event = jsonEncode({
      'type': 'file',
      'staged': staged.path,
      'path': '书/v1.epub',
      'variant': 'tw',
      'merged': false,
      'quality': {
        'editions': editions,
        'sources': ['輕之國度'],
        'images': 4,
        'missingImages': 2,
        'fanCredit': fanCredit,
      },
      'volumes': [
        {'name': 'v1', 'key': 'k', 'chapterCount': 3},
      ],
    });
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [
        ...jobProgram.skip(1),
        'emit',
        event,
      ]),
      engineDir: (_) => dataDir.path,
    );
    final id = runner.enqueue(
      NewJob(
        source: source,
        bookId: bookId,
        bookTitle: '书',
        volumes: const ['v1'],
        merge: false,
        traditional: true,
      ),
    );
    for (var i = 0; i < 100 && job(id)['status'] != 'done'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return id;
  }

  test('records file quality and counts missing images', () async {
    final id = await runFileJob();
    expect(job(id)['status'], 'done');
    expect(job(id)['missing_images'], 2);
    expect(job(id)['message'], contains('2 張插圖下載失敗'));
    final d = db.select('SELECT * FROM downloads WHERE job_id = ?', [
      id,
    ]).single;
    expect(d['editions'], 'fan');
    expect(d['sources'], '輕之國度');
    expect(d['images'], 4);
    expect(d['missing_images'], 2);
    final file = File(p.join(runner.libraryDir, '书', 'v1.epub'));
    expect(file.readAsStringSync(), 'epub-bilinovel');
    expect(d['file_size'], file.lengthSync());
    expect(d['edition_inferred'], 0);
  });

  test('records an inferred edition for a fan credit', () async {
    final id = await runFileJob(editions: '', fanCredit: true);
    expect(job(id)['status'], 'done');
    final d = db.select('SELECT * FROM downloads WHERE job_id = ?', [
      id,
    ]).single;
    expect(d['editions'], 'fan');
    expect(d['edition_inferred'], 1);
  });

  test('keeps the same volume from another source and edition', () async {
    await runFileJob();
    await runFileJob(source: 'wenku8', bookId: 7, editions: 'tw');
    await runFileJob();
    final paths = [
      for (final r in db.select(
        'SELECT file_path FROM downloads ORDER BY file_path',
      ))
        r['file_path'],
    ];
    expect(paths, ['书/v1.epub', '书/v1［台版・輕小說文庫］.epub']);
    expect(
      File(
        p.join(runner.libraryDir, '书', 'v1［台版・輕小說文庫］.epub'),
      ).readAsStringSync(),
      'epub-wenku8',
    );
  });

  test('an interrupted job resumes with the volumes not stored yet', () async {
    final id = addJob('running', ['v1', 'v2', 'v3']);
    addDownload(id, 'v1');
    final seen = File(p.join(dataDir.path, 'seen-spec.json'));
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [
        ...jobProgram.skip(1),
        'copy',
        seen.path,
      ]),
      engineDir: (_) => dataDir.path,
    )..start();
    for (var i = 0; i < 100 && job(id)['status'] != 'done'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(job(id)['status'], 'done');
    final spec = jsonDecode(seen.readAsStringSync()) as Map<String, Object?>;
    expect(spec['volumes'], ['v2', 'v3']);
    // The finished message counts the volume stored before the restart.
    expect(job(id)['message'], contains('1 個檔案'));
    // Its chapters stay counted as done.
    expect(job(id)['progress_base'], 1);
    expect(job(id)['progress_done'], 1);
  });

  test(
    'a job whose volumes are all stored finishes without a process',
    () async {
      final id = addJob('running', ['v1']);
      addDownload(id, 'v1');
      runner = JobRunner(
        db,
        dataDir: dataDir.path,
        command: _noJobProcess,
        engineDir: (_) => dataDir.path,
      )..start();
      for (var i = 0; i < 100 && job(id)['status'] != 'done'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(job(id)['status'], 'done');
    },
  );

  test('holds the queue while the library folder is away', () async {
    final away = p.join(dataDir.path, 'unplugged');
    File(
      p.join(dataDir.path, 'library.json'),
    ).writeAsStringSync(jsonEncode({'dir': away}));
    final id = addJob('queued', ['v1']);
    addDownload(id, 'v1');
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: _noJobProcess,
      engineDir: (_) => dataDir.path,
      library: LibraryLocation(dataDir.path, configurable: true),
      heldRetry: const Duration(milliseconds: 20),
    )..start();
    // A held queue gives no signal: wait a bounded time, several retry
    // periods, in which a wrong start would show.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(job(id)['status'], 'queued');
    // Plugged back in: the queue goes on by itself.
    Directory(away).createSync();
    for (var i = 0; i < 100 && job(id)['status'] != 'done'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(job(id)['status'], 'done');
  });

  group('pause', () {
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(done(), isTrue);
    }

    JobRunner hanging() => JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [...jobProgram.skip(1), 'hang']),
      engineDir: (_) => dataDir.path,
    );

    test('a paused queued job waits until resumed', () async {
      final id = addJob('queued', ['v1']);
      addDownload(id, 'v1');
      expect(runner.pause(id), isTrue);
      expect(runner.pause(id), isFalse);
      runner.start();
      // Nothing signals a job that stays paused; a wrong start would show
      // within this bounded wait.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(job(id)['status'], 'paused');
      expect(runner.hasPendingForBook('bilinovel', 1), isTrue);
      expect(runner.resumeJob(id), isTrue);
      await until(() => job(id)['status'] == 'done');
      expect(runner.resumeJob(id), isFalse);
    });

    test(
      'pausing a running job stops its process and keeps its place',
      () async {
        runner = hanging();
        final id = runner.enqueue(
          const NewJob(
            source: 'bilinovel',
            bookId: 1,
            bookTitle: '书',
            volumes: ['v1', 'v2'],
            merge: false,
            traditional: true,
          ),
        );
        final later = addJob('queued', ['v1']);
        await until(() => job(id)['progress_total'] == 5);
        addDownload(id, 'v1');
        expect(runner.pause(id), isTrue);
        await until(() => job(id)['status'] == 'paused');
        expect(job(id)['current_label'], '');
        // Progress falls back to the stored volume.
        expect(job(id)['progress_done'], 1);
        // The next job runs meanwhile.
        await until(() => job(later)['status'] == 'running');
        expect(runner.cancel(later), isTrue);
        await until(() => job(later)['status'] == 'cancelled');
        expect(runner.cancel(id), isTrue);
        expect(job(id)['status'], 'cancelled');
      },
    );

    test('pausing the queue requeues the running job at the head', () async {
      runner = hanging();
      final first = addJob('queued', ['v1']);
      final second = addJob('queued', ['v1']);
      runner.start();
      await until(() => job(first)['status'] == 'running');
      runner.pauseQueue();
      expect(runner.queuePaused, isTrue);
      await until(() => job(first)['status'] == 'queued');
      // Bounded wait for a start that must not happen.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(job(second)['status'], 'queued');
      expect(queueOrder(), [first, second]);

      // A restart keeps the queue paused.
      runner = hanging()..start();
      // Bounded wait for a start that must not happen.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(job(first)['status'], 'queued');

      runner.pause(second);
      expect(runner.resumeAll(), 1);
      expect(runner.queuePaused, isFalse);
      await until(() => job(first)['status'] == 'running');
      expect(runner.cancelAll(), 2);
      await until(() => job(first)['status'] == 'cancelled');
      expect(job(second)['status'], 'cancelled');
    });

    test('shutdown ends the running job and starts nothing more', () async {
      runner = hanging();
      final first = addJob('queued', ['v1']);
      final second = addJob('queued', ['v1']);
      runner.start();
      await until(() => job(first)['progress_total'] == 5);
      runner.shutdown();
      // Requeued at the head, like a job a restart interrupted.
      await until(() => job(first)['status'] == 'queued' && !runner.busy);
      // Bounded wait for a start that must not happen.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(runner.busy, isFalse);
      expect(queueOrder(), [first, second]);
    });

    for (final (name, stop) in <(String, void Function(JobRunner))>[
      ('the queue pauses', (r) => r.pauseQueue()),
      ('the server shuts down', (r) => r.shutdown()),
    ]) {
      test('a pause holds when $name before the job ends', () async {
        runner = hanging();
        final id = addJob('queued', ['v1']);
        runner.start();
        await until(() => job(id)['progress_total'] == 5);
        expect(runner.pause(id), isTrue);
        stop(runner);
        await until(() => !runner.busy);
        expect(job(id)['status'], 'paused');
      });

      test('a cancel holds over a pause when $name', () async {
        runner = hanging();
        final id = addJob('queued', ['v1']);
        runner.start();
        await until(() => job(id)['progress_total'] == 5);
        expect(runner.pause(id), isTrue);
        expect(runner.cancel(id), isTrue);
        stop(runner);
        await until(() => !runner.busy);
        expect(job(id)['status'], 'cancelled');
      });
    }

    test('resumeQueue leaves jobs paused one by one', () {
      final id = addJob('queued', ['v1']);
      runner.pauseQueue();
      runner.pause(id);
      runner.resumeQueue();
      expect(runner.queuePaused, isFalse);
      expect(job(id)['status'], 'paused');
    });
  });

  Future<void> waitFor(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(done(), isTrue);
  }

  test('a job that cannot be prepared fails and the queue goes on', () async {
    db.execute(
      'INSERT INTO jobs (book_id, book_title, volumes_json, merge, '
      "traditional, origin, status, created_at) VALUES (1, '书', 'not json', "
      "0, 1, 'manual', 'queued', ?)",
      [nowIso()],
    );
    final broken = db.lastInsertRowId;
    final next = addJob('queued', ['v1']);
    addDownload(next, 'v1');
    runner.start();
    await waitFor(() => job(next)['status'] == 'done');
    expect(job(broken)['status'], 'failed');
    expect(job(broken)['message'], startsWith('下載任務發生錯誤：'));
  });

  test('a file the server cannot store fails only that job', () async {
    final reports = <EngineException?>[];
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [
        ...jobProgram.skip(1),
        'emit',
        jsonEncode({
          'type': 'file',
          'staged': p.join(dataDir.path, 'absent.epub'),
          'path': '书/v1.epub',
          'variant': 'tw',
          'merged': false,
          'volumes': [
            {'name': 'v1', 'key': 'k', 'chapterCount': 3},
          ],
        }),
      ]),
      engineDir: (_) => dataDir.path,
      onFinished: (_, error) => reports.add(error),
    );
    final id = runner.enqueue(
      const NewJob(
        source: 'bilinovel',
        bookId: 1,
        bookTitle: '书',
        volumes: ['v1'],
        merge: false,
        traditional: true,
      ),
    );
    await waitFor(() => job(id)['status'] == 'failed');
    expect(job(id)['message'], startsWith('無法處理下載結果：'));
    expect(db.select('SELECT 1 FROM downloads'), isEmpty);
    // A local failure says nothing about the site's health.
    expect(reports, isEmpty);
    expect(runner.busy, isFalse);
  });

  test('reports how a job went, with the engine\'s error code', () async {
    final reports = <EngineException?>[];
    JobRunner emitting(Map<String, Object?> event) => JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [
        ...jobProgram.skip(1),
        'emit',
        jsonEncode(event),
      ]),
      engineDir: (_) => dataDir.path,
      onFinished: (_, error) => reports.add(error),
    );
    Future<int> run(Map<String, Object?> event) async {
      runner = emitting(event);
      final id = runner.enqueue(
        const NewJob(
          source: 'bilinovel',
          bookId: 1,
          bookTitle: '书',
          volumes: ['v1'],
          merge: false,
          traditional: true,
        ),
      );
      await waitFor(() => job(id)['finished_at'] != null && !runner.busy);
      return id;
    }

    final limited = await run({
      'type': 'error',
      'message': '請稍後再試',
      'code': 'rate_limited',
    });
    expect(job(limited)['status'], 'failed');
    expect(job(limited)['message'], '請稍後再試');
    expect(reports.single!.message, '請稍後再試');
    expect(isRateLimit(reports.single), isTrue);

    // The text alone never makes a rate limit.
    final failed = await run({'type': 'error', 'message': 'HTTP 429'});
    expect(job(failed)['status'], 'failed');
    expect(reports.last!.message, 'HTTP 429');
    expect(isRateLimit(reports.last), isFalse);

    await run({'type': 'label', 'label': 'v1'});
    expect(reports.last, isNull);
  });

  group('a download that prints nothing', () {
    // Generous next to the start of a job process and its 250 ms interval.
    const limit = Duration(seconds: 3);
    final reports = <EngineException?>[];
    setUp(reports.clear);

    JobRunner watching(String mode) => JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, [...jobProgram.skip(1), mode]),
      engineDir: (_) => dataDir.path,
      onFinished: (_, error) => reports.add(error),
      downloadIdleTimeout: limit,
    );

    Future<void> ended(int id) async {
      for (var i = 0; i < 600 && job(id)['finished_at'] == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(job(id)['finished_at'], isNotNull);
    }

    test('is ended, without blaming the site, and the queue goes on', () async {
      runner = watching('silent');
      final hung = addJob('queued', ['v1']);
      // Nothing left to fetch, so it finishes without a process.
      final next = addJob('queued', ['v1']);
      addDownload(next, 'v1');
      runner.start();
      await ended(next);
      expect(job(hung)['status'], 'failed');
      expect(job(hung)['message'], contains('沒有任何輸出'));
      expect(job(next)['status'], 'done');
      // Only the finished job reports on the source.
      expect(reports, [null]);
    });

    test('output on either stream keeps a slow download alive', () async {
      runner = watching('chatty');
      final onStdout = addJob('queued', ['v1']);
      final onStderr = addJob('queued', ['v1']);
      db.execute("UPDATE jobs SET source = 'wenku8' WHERE id = ?", [onStderr]);
      runner.start();
      await ended(onStdout);
      await ended(onStderr);
      expect(job(onStdout)['status'], 'done', reason: 'stdout');
      expect(job(onStderr)['status'], 'done', reason: 'stderr');
    });
  });

  test(
    'a failure the job calls local does not count against the source',
    () async {
      final reports = <EngineException?>[];
      Future<Row> run(Map<String, Object?> event) async {
        runner = JobRunner(
          db,
          dataDir: dataDir.path,
          command: JobCommand(jobProgram.first, [
            ...jobProgram.skip(1),
            'emit',
            jsonEncode(event),
          ]),
          engineDir: (_) => dataDir.path,
          onFinished: (_, error) => reports.add(error),
        );
        final id = runner.enqueue(
          const NewJob(
            source: 'bilinovel',
            bookId: 1,
            bookTitle: '书',
            volumes: ['v1'],
            merge: false,
            traditional: true,
          ),
        );
        await waitFor(() => job(id)['finished_at'] != null && !runner.busy);
        return job(id);
      }

      final local = await run({
        'type': 'error',
        'message': '磁碟已滿',
        'local': true,
      });
      expect(local['status'], 'failed');
      expect(local['message'], '磁碟已滿');
      expect(reports, isEmpty);

      final remote = await run({'type': 'error', 'message': '找不到這本書'});
      expect(remote['status'], 'failed');
      expect(reports.single!.message, '找不到這本書');
    },
  );

  test('holds the queue while canStart says no', () async {
    final id = addJob('queued', ['v1']);
    addDownload(id, 'v1');
    var allowed = false;
    var asked = 0;
    runner =
        JobRunner(
            db,
            dataDir: dataDir.path,
            command: _noJobProcess,
            engineDir: (_) => dataDir.path,
            heldRetry: const Duration(milliseconds: 20),
          )
          ..canStart = () {
            asked++;
            return allowed;
          };
    runner.start();
    // Asked again after a refusal: the queue was held, not just slow.
    await waitFor(() => asked >= 3);
    expect(job(id)['status'], 'queued');
    // Allowed again: the held queue looks again by itself.
    allowed = true;
    await waitFor(() => job(id)['status'] == 'done');
  });

  test('a finished job keeps only the logs of its stage', () async {
    final id = addJob('running', ['v1']);
    addDownload(id, 'v1');
    final stage = Directory(p.join(runner.jobDir(id), 'stage'));
    Directory(p.join(stage.path, 'out', 'cache')).createSync(recursive: true);
    File(p.join(stage.path, 'out', 'cache', '1.html')).writeAsStringSync('x');
    File(p.join(stage.path, 'a.epub')).writeAsStringSync('x');
    File(p.join(stage.path, 'bili_novel.log')).writeAsStringSync('x');
    runner.start();
    await waitFor(() => job(id)['status'] == 'done');
    expect(stage.listSync().map((e) => p.basename(e.path)), ['bili_novel.log']);
  });

  test('retryOf returns null for done jobs or nothing left', () {
    expect(runner.retryOf(addJob('done', ['v1'])), isNull);
    final id = addJob('failed', ['v1']);
    addDownload(id, 'v1');
    expect(runner.retryOf(id), isNull);
  });
}
