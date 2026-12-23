import 'dart:async';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/probe/probe_service.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

NovelInfo _book(int id, int volumes, {bool blocked = false}) => NovelInfo(
  id: id,
  title: '书$id',
  author: '',
  status: '',
  tags: const [],
  publisher: null,
  description: null,
  coverUrl: null,
  blocked: blocked,
  volumes: [for (var i = 1; i <= volumes; i++) VolumeInfo('卷$i', 3, 'k$id-$i')],
);

/// Records every engine call; each call waits for [release] when set.
class _FakeEngine {
  final calls = <(String, int, List<String>)>[];
  Completer<void>? gate;
  Object? failWith;

  Stream<VolumeInspection> inspect(
    String source,
    int bookId,
    List<String> volumes,
  ) async* {
    calls.add((source, bookId, volumes));
    await gate?.future;
    if (failWith case final e?) throw e;
    for (final v in volumes) {
      yield VolumeInspection(
        volume: v,
        creditLines: const ['台版 转自 轻之国度'],
        illustrations: 3,
      );
    }
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

Future<void> _idle(ProbeService probes, String workId) async {
  for (var i = 0; i < 100 && probes.status(workId).running; i++) {
    await _settle();
  }
}

void main() {
  late Database db;
  late _FakeEngine engine;
  late DateTime now;
  late ProbeService probes;

  setUp(() {
    db = openMemoryDatabase();
    engine = _FakeEngine();
    now = DateTime.utc(2026, 12, 7);
    probes = ProbeService(
      store: ProbeStore(db),
      inspect: engine.inspect,
      supports: (s) => s != 'nope',
      now: () => now,
      backoff: const Duration(milliseconds: 1),
      batchGap: Duration.zero,
    );
  });
  tearDown(() => db.close());

  test('samples the first and latest volume before the rest', () async {
    probes.request('a:1', {'a': _book(1, 5)});
    await _idle(probes, 'a:1');
    expect(engine.calls.map((c) => c.$3), [
      ['卷1', '卷5'],
      ['卷2', '卷3'],
      ['卷4'],
    ]);
    final status = probes.status('a:1');
    expect((status.running, status.done, status.total), (false, 5, 5));
    expect(db.select('SELECT * FROM probes'), hasLength(5));

    // Everything is fresh now, so a second visit starts nothing.
    probes.request('a:1', {'a': _book(1, 5)});
    expect(probes.status('a:1').total, 0);
    await _settle();
    expect(engine.calls, hasLength(3));
  });

  test('sources run in parallel, one process each', () async {
    engine.gate = Completer();
    probes.request('a:1', {'a': _book(1, 4), 'b': _book(2, 2)});
    await _settle();
    expect(engine.calls.map((c) => c.$1), ['a', 'b']);
    final running = probes.status('a:1');
    expect(running.running, isTrue);
    expect(running.etaSeconds, greaterThan(0));
    expect(probes.pending('a', 1), hasLength(4));
    engine.gate!.complete();
    await _idle(probes, 'a:1');
    expect(engine.calls.where((c) => c.$1 == 'a'), hasLength(2));
  });

  test('pauses when the page stops polling and resumes on touch', () async {
    probes.request('a:1', {'a': _book(1, 5)});
    // Let the first batch start, then let the lease lapse.
    now = now.add(const Duration(minutes: 1));
    await _settle();
    await _settle();
    expect(engine.calls, hasLength(1));
    expect(probes.status('a:1').running, isTrue);

    probes.touch('a:1');
    await _idle(probes, 'a:1');
    expect(engine.calls, hasLength(3));
  });

  test('a book lookup holds new batches of its source until it ends', () async {
    engine.gate = Completer();
    probes.request('a:1', {'a': _book(1, 5), 'b': _book(2, 4)});
    await _settle();
    expect(engine.calls, hasLength(2));

    // The running batch finishes; the next one of 'a' waits for the lookup.
    final lookup = Completer<void>();
    probes.holdDuring('a', lookup.future);
    final failing = Completer<void>();
    probes.holdDuring('a', failing.future);
    engine.gate!.complete();
    for (var i = 0; i < 20; i++) {
      await _settle();
    }
    expect(engine.calls.where((c) => c.$1 == 'a'), hasLength(1));
    // Other sources are not held.
    expect(engine.calls.where((c) => c.$1 == 'b'), hasLength(2));

    lookup.complete();
    failing.completeError(Exception('site down'));
    await _idle(probes, 'a:1');
    expect(engine.calls.where((c) => c.$1 == 'a'), hasLength(3));
  });

  test('followed books are probed without a lease', () async {
    now = now.add(const Duration(hours: 1));
    probes.requestFollowed('a', _book(3, 4), ['卷3', '卷4']);
    for (var i = 0; i < 20; i++) {
      await _settle();
    }
    expect(engine.calls.single.$3, ['卷4', '卷3']);
    expect(probes.pending('a', 3), isEmpty);
  });

  test('skips blocked books and sources without inspect', () async {
    probes.request('a:1', {
      'a': _book(1, 2, blocked: true),
      'nope': _book(2, 2),
    });
    await _settle();
    expect(engine.calls, isEmpty);
    expect(probes.status('a:1').running, isFalse);
  });

  test('an engine failure is recorded for the whole book', () async {
    engine.failWith = StateError('目錄讀取失敗');
    probes.request('a:1', {'a': _book(1, 3)});
    await _idle(probes, 'a:1');
    expect(engine.calls, hasLength(1));
    final errors = db.select('SELECT error FROM probes');
    expect(errors, hasLength(3));
    // People see the message, not Dart's "Bad state:" prefix.
    expect(errors.first['error'], '目錄讀取失敗');
    expect(probes.status('a:1').done, 3);
  });

  test('a rate limit keeps every volume queued until the rest ends', () async {
    engine.failWith = const EngineException('請稍後再試', code: rateLimitedCode);
    probes.request('a:1', {'a': _book(1, 3)});
    await _settle();
    await _settle();
    expect(db.select('SELECT 1 FROM probes'), isEmpty);
    expect(probes.status('a:1').running, isTrue);

    engine.failWith = null;
    now = now.add(const Duration(seconds: 1));
    probes.touch('a:1');
    for (var i = 0; i < 50 && probes.status('a:1').running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(probes.status('a:1').running, isFalse);
    expect(db.select('SELECT 1 FROM probes WHERE error IS NULL'), hasLength(3));
  });

  test('a message that only mentions 429 is an ordinary failure', () async {
    // Decided by the engine's code, never by the text: a book id or a URL
    // may hold these digits.
    engine.failWith = const EngineException('HTTP 500: /novel/1429.html');
    final batches = <(String, Object?)>[];
    probes = ProbeService(
      store: ProbeStore(db),
      inspect: engine.inspect,
      supports: (source) => source != 'nope',
      batchGap: Duration.zero,
      backoff: const Duration(milliseconds: 1),
      onBatch: (source, error) => batches.add((source, error)),
      now: () => now,
    );
    probes.request('a:1', {'a': _book(1, 3)});
    await _idle(probes, 'a:1');
    expect(db.select('SELECT error FROM probes'), hasLength(3));
    expect(batches.single.$1, 'a');
    expect(isRateLimit(batches.single.$2), isFalse);
  });
}
