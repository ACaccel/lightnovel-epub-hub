import 'package:lightnovel_epub_hub/catalog/source_indexer.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/health/source_health.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

class _Indexer implements SourceIndexer {
  @override
  final String source = 'wenku8';
  @override
  IndexStatus status = const IndexStatus(
    state: IndexState.idle,
    pagesDone: 0,
    pagesTotal: 0,
    bookCount: 0,
  );

  void set(
    IndexState state, {
    String? error,
    DateTime? lastUpdated,
    bool rateLimited = false,
  }) => status = IndexStatus(
    state: state,
    pagesDone: 0,
    pagesTotal: 0,
    bookCount: 0,
    error: error,
    lastUpdated: lastUpdated,
    rateLimited: rateLimited,
  );

  @override
  Future<void> ensureFresh() async {}
}

void main() {
  late Database db;
  late DateTime now;
  late Map<String, Object? Function()> outcomes;
  late List<String> checked;

  SourceHealth make() => SourceHealth(
    db,
    sources: const ['bilinovel', 'wenku8'],
    check: (source) async {
      checked.add(source);
      final error = outcomes[source]?.call();
      if (error is Exception) throw error;
      if (error != null) throw StateError('$error');
    },
    retryDelay: Duration.zero,
    now: () => now,
  );

  Map<String, Object?> of(SourceHealth h, String source) =>
      h.toJson()[source] as Map<String, Object?>;

  setUp(() {
    db = openMemoryDatabase();
    now = DateTime.utc(2026, 12, 9, 8);
    outcomes = {};
    checked = [];
  });

  tearDown(() => db.close());

  group('daily check', () {
    test('runs once a day while the source works', () async {
      final h = make();
      await h.checkIfDue();
      expect(checked, ['bilinovel', 'wenku8']);
      now = now.add(const Duration(hours: 23));
      await h.checkIfDue();
      expect(checked, hasLength(2));
      now = now.add(const Duration(hours: 1));
      await h.checkIfDue();
      expect(checked, hasLength(4));
      expect(of(h, 'wenku8'), containsPair('ok', true));
    });

    test('a failure is retried once before it counts', () async {
      var calls = 0;
      outcomes['wenku8'] = () => ++calls == 1 ? 'timeout' : null;
      final h = make();
      await h.checkIfDue();
      expect(calls, 2);
      expect(h.isOk('wenku8'), isTrue);
    });

    test(
      'a lasting failure marks the source, every tick looks again',
      () async {
        outcomes['wenku8'] = () => 'HTTP 503';
        final h = make();
        await h.checkIfDue();
        expect(of(h, 'wenku8'), {
          'ok': false,
          'since': now.toIso8601String(),
          // The message alone, without Dart's "Bad state:" prefix.
          'reason': 'HTTP 503',
          'checkedAt': now.toIso8601String(),
        });
        expect(h.isOk('bilinovel'), isTrue);

        checked.clear();
        now = now.add(const Duration(hours: 1));
        outcomes['wenku8'] = () => null;
        await h.checkIfDue();
        expect(checked, ['wenku8']);
        expect(of(h, 'wenku8'), containsPair('ok', true));
        expect(of(h, 'wenku8'), containsPair('since', now.toIso8601String()));
      },
    );

    test('a rate limit is no verdict', () async {
      outcomes['wenku8'] = () =>
          const EngineException('請稍後再試', code: rateLimitedCode);
      final h = make();
      await h.checkIfDue();
      expect(h.isOk('wenku8'), isTrue);
      // Only one attempt: retrying a rate limit makes it worse.
      expect(checked.where((s) => s == 'wenku8'), hasLength(1));
    });

    test('a message that only mentions 429 is a failure', () async {
      // The engine's code decides, not the text: these digits also occur in
      // book ids and addresses.
      outcomes['wenku8'] = () => 'HTTP 500: /book/1429.htm';
      final h = make();
      await h.checkIfDue();
      expect(h.isOk('wenku8'), isFalse);
      expect(checked.where((s) => s == 'wenku8'), hasLength(2));
    });
  });

  group('everyday work', () {
    test('needs several failures in a row within the window', () {
      final h = make();
      for (var i = 0; i < 4; i++) {
        h.report('wenku8', error: 'HTTP 500');
      }
      expect(h.isOk('wenku8'), isTrue);
      h.report('wenku8', error: 'HTTP 500');
      expect(h.isOk('wenku8'), isFalse);
      expect(of(h, 'wenku8'), containsPair('reason', 'HTTP 500'));
      h.report('wenku8');
      expect(h.isOk('wenku8'), isTrue);
    });

    test('a success in between starts the count again', () {
      final h = make();
      for (var i = 0; i < 4; i++) {
        h.report('wenku8', error: 'x');
      }
      h.report('wenku8');
      for (var i = 0; i < 4; i++) {
        h.report('wenku8', error: 'x');
      }
      expect(h.isOk('wenku8'), isTrue);
    });

    test('failures older than the window are forgotten', () {
      final h = make();
      for (var i = 0; i < 4; i++) {
        h.report('wenku8', error: 'x');
      }
      now = now.add(const Duration(hours: 25));
      h.report('wenku8', error: 'x');
      expect(h.isOk('wenku8'), isTrue);
    });

    test('rate limits and unknown sources are ignored', () {
      final h = make();
      for (var i = 0; i < 10; i++) {
        h.report('wenku8', error: '輕小說文庫限制請求頻率', rateLimited: true);
        h.report('esjzone', error: 'x');
      }
      expect(h.isOk('wenku8'), isTrue);
      expect(h.toJson().keys, ['bilinovel', 'wenku8']);
    });
  });

  test('an indexer counts each finished or failed crawl once', () {
    final h = make();
    final ix = _Indexer()..set(IndexState.idle, lastUpdated: now);
    // The first look shows an old crawl, which proves nothing.
    h.observeIndexer(ix);
    for (var i = 0; i < 4; i++) {
      h.report('wenku8', error: 'x');
    }
    h.observeIndexer(ix);
    expect(h.isOk('wenku8'), isTrue);

    ix.set(IndexState.error, error: 'HTTP 403', lastUpdated: now);
    h.observeIndexer(ix);
    expect(h.isOk('wenku8'), isFalse);
    // Still the same failure an hour later: not counted again.
    final before = h.toJson();
    h.observeIndexer(ix);
    expect(h.toJson(), before);

    ix.set(IndexState.idle, lastUpdated: now.add(const Duration(days: 1)));
    h.observeIndexer(ix);
    expect(h.isOk('wenku8'), isTrue);
  });

  test('an indexer stopped by a rate limit is not counted', () {
    final h = make();
    final ix = _Indexer()..set(IndexState.idle, lastUpdated: now);
    h.observeIndexer(ix);
    for (var i = 0; i < 4; i++) {
      h.report('wenku8', error: 'x');
    }
    ix.set(IndexState.error, error: '請稍後再試', rateLimited: true);
    h.observeIndexer(ix);
    expect(h.isOk('wenku8'), isTrue);
  });

  test('the state survives a restart', () async {
    outcomes['wenku8'] = () => 'HTTP 503';
    await make().checkIfDue();
    final again = make();
    expect(again.isOk('wenku8'), isFalse);
    checked.clear();
    now = now.add(const Duration(minutes: 30));
    // Failing sources are looked at on the next tick, even after a restart.
    await again.checkIfDue();
    expect(checked.toSet(), {'wenku8'});
  });
}
