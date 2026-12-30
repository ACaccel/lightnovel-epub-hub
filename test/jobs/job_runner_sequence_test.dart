import 'dart:io';
import 'dart:math';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// Job stand-in: runs until a file `go` appears in its job folder, next to
/// the spec it is given. Gives up after a minute, so none outlives a run.
const _jobProgram = r'''
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  stdout.add(utf8.encode('@@BNS-EVENT {"type":"total","chapters":1,"bookTitle":"书"}\n'));
  final go = File('${File(args.last).parent.path}/go');
  for (var i = 0; i < 12000 && !go.existsSync(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  stdout.add(utf8.encode('@@BNS-EVENT {"type":"done"}\n'));
}
''';

const _seeds = 20;
const _operations = 30;
const _sources = ['bilinovel', 'wenku8'];

/// One random run: a runner, and what the user has asked of it.
class _Session {
  final Random random;
  final Database db = openMemoryDatabase();
  final Directory data = Directory.systemTemp.createTempSync('sequence_test');
  final List<String> program;
  late JobRunner runner;

  /// Every operation so far, for the failure message.
  final log = <String>[];

  /// Jobs the user paused and has not resumed, and jobs they cancelled.
  final paused = <int>{};
  final cancelled = <int>{};

  /// Jobs seen as cancelled; they must stay so.
  final ended = <int>{};

  _Session(int seed, this.program) : random = Random(seed) {
    runner = _newRunner();
  }

  JobRunner _newRunner() => JobRunner(
    db,
    dataDir: data.path,
    command: JobCommand(program.first, program.sublist(1)),
    engineDir: (_) => data.path,
  );

  Map<int, ({String source, String status})> jobs() => {
    for (final r in db.select('SELECT id, source, status FROM jobs'))
      r['id'] as int: (
        source: r['source'] as String,
        status: r['status'] as String,
      ),
  };

  List<int> _with(Set<String> statuses) => [
    for (final MapEntry(:key, :value) in jobs().entries)
      if (statuses.contains(value.status)) key,
  ];

  /// Holds at every moment, settled or not.
  void check() {
    final all = jobs();
    String why(String what) => '$what\n${log.join(', ')}\n$all';
    for (final source in _sources) {
      expect(
        all.values.where((j) => j.source == source && j.status == 'running'),
        hasLength(lessThanOrEqualTo(1)),
        reason: why('two $source jobs run'),
      );
    }
    for (final id in paused) {
      expect(
        all[id]!.status,
        isNot('done'),
        reason: why('job $id finished while paused'),
      );
    }
    for (final id in ended) {
      expect(
        all[id]!.status,
        'cancelled',
        reason: why('job $id left cancelled'),
      );
    }
    ended.addAll(_with({'cancelled'}));
  }

  /// What still has to happen before the runner is at rest; null if nothing.
  String? _pending() {
    final all = jobs();
    for (final id in {...paused, ...cancelled}) {
      if (all[id]!.status == 'running') return 'job $id has not stopped';
    }
    for (final id in cancelled) {
      if (all[id]!.status != 'cancelled') {
        return 'job $id is ${all[id]!.status}, not cancelled';
      }
    }
    if (runner.queuePaused && runner.busy) return 'jobs run in a paused queue';
    for (final source in _sources) {
      final mine = all.values.where((j) => j.source == source);
      final running = mine.where((j) => j.status == 'running').length;
      if (runner.isBusy(source) != (running == 1)) {
        return '$source: $running running rows, busy ${runner.isBusy(source)}';
      }
      if (!runner.queuePaused &&
          running == 0 &&
          mine.any((j) => j.status == 'queued')) {
        return '$source has queued jobs and none runs';
      }
    }
    return null;
  }

  Future<void> until(String? Function() pending) async {
    final watch = Stopwatch()..start();
    for (var left = pending(); left != null; left = pending()) {
      if (watch.elapsed > const Duration(seconds: 10)) {
        fail('$left\n${log.join(', ')}\n${jobs()}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 2));
      check();
    }
  }

  Future<void> settle() => until(_pending);

  void release(int id) => File(p.join(runner.jobDir(id), 'go')).createSync();

  int? _any(Iterable<int> ids) =>
      ids.isEmpty ? null : ids.elementAt(random.nextInt(ids.length));

  /// A job of one of [statuses] mostly, sometimes any job: operations on a
  /// job in the wrong state must change nothing.
  int? _pick(Set<String> statuses) {
    final fitting = _with(statuses);
    return fitting.isEmpty || random.nextInt(5) == 0
        ? _any(jobs().keys)
        : _any(fitting);
  }

  Future<void> step() async {
    switch (random.nextInt(20)) {
      case < 5:
        final source = _sources[random.nextInt(2)];
        final id = runner.enqueue(
          NewJob(
            source: source,
            bookId: log.length,
            bookTitle: '书',
            volumes: const ['v1'],
            merge: false,
            traditional: true,
          ),
        );
        log.add('enqueue $source=$id');
      case < 8:
        if (_pick({'queued', 'running'}) case final id?) {
          final done = runner.pause(id);
          // A cancel that has not taken effect yet still wins.
          if (done && !cancelled.contains(id)) paused.add(id);
          log.add('pause $id $done');
        }
      case < 10:
        if (_pick({'paused'}) case final id?) {
          final done = runner.resumeJob(id);
          if (done) paused.remove(id);
          log.add('resume $id $done');
        }
      case < 12:
        if (_pick({'queued', 'running', 'paused'}) case final id?) {
          final done = runner.cancel(id);
          if (done) {
            paused.remove(id);
            cancelled.add(id);
          }
          log.add('cancel $id $done');
        }
      case 12:
        runner.pauseQueue();
        log.add('pauseQueue');
      case 13:
        runner.resumeQueue();
        log.add('resumeQueue');
      case 14:
        // A job whose pause has not taken effect yet is not resumed.
        paused.removeAll(_with({'paused'}));
        runner.resumeAll();
        log.add('resumeAll');
      case 15:
        final ids = _with({'queued'})..shuffle(random);
        runner.reorder(ids);
        log.add('reorder $ids');
      case 16:
        log.add('restart');
        runner.shutdown();
        await until(() => runner.busy ? 'shutdown leaves jobs running' : null);
        expect(_with({'running'}), isEmpty, reason: log.join(', '));
        runner = _newRunner()..start();
      default:
        if (_any(_with({'running'})) case final id?) {
          // A job about to stop may end either way; let it stop first.
          await settle();
          if (jobs()[id]!.status != 'running') return;
          release(id);
          log.add('finish $id');
          await until(
            () => jobs()[id]!.status == 'running' ? 'job $id runs on' : null,
          );
        }
    }
  }

  Future<void> run() async {
    for (var i = 0; i < _operations; i++) {
      await step();
      check();
      // Now and then the next operation comes before this one took effect.
      if (random.nextInt(4) != 0) await settle();
      check();
    }
    await settle();
    paused.clear();
    runner.resumeAll();
    log.add('resumeAll at the end');
    await until(() {
      for (final id in _with({'running'})) {
        release(id);
      }
      final left = _with({'queued', 'running', 'paused'});
      return left.isEmpty && !runner.busy ? null : 'jobs $left never ended';
    });
    expect(_with({'failed'}), isEmpty, reason: log.join(', '));
  }

  Future<void> close() async {
    runner.shutdown();
    await until(() => runner.busy ? 'jobs still run at the end' : null);
    db.close();
    data.deleteSync(recursive: true);
  }
}

void main() {
  late List<String> program;
  setUpAll(() async => program = await dartProgram(_jobProgram));

  for (var seed = 0; seed < _seeds; seed++) {
    test('seed $seed: $_operations random operations', () async {
      final session = _Session(seed, program);
      addTearDown(session.close);
      await session.run();
    });
  }
}
