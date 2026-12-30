import 'package:lightnovel_epub_hub/catalog/probe_indexer.dart';
import 'package:lightnovel_epub_hub/catalog/source_indexer.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:test/test.dart';

void main() {
  /// Ids 1-12 exist except 4; 3 is blocked.
  Stream<ProbeEntry> fake(int from, int to) async* {
    for (var id = from; id <= to; id++) {
      yield id > 12 || id == 4
          ? ProbeEntry(id: id, missing: true)
          : ProbeEntry(
              id: id,
              title: '书$id',
              author: '作者',
              updated: '2026-01-0${id % 9 + 1}',
              blocked: id == 3,
            );
    }
  }

  test('full pass stops after consecutive misses past the last book', () async {
    final db = openMemoryDatabase();
    final calls = <(int, int)>[];
    final ix = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (a, b) {
        calls.add((a, b));
        return fake(a, b);
      },
      batchSize: 5,
      missStop: 6,
    );
    await ix.ensureFresh();
    expect(ix.status.state, IndexState.idle);
    expect(ix.status.bookCount, 11);
    expect(calls.last.$2, greaterThanOrEqualTo(18));
    expect(calls.length, lessThanOrEqualTo(4));
    expect(
      db.select("SELECT blocked FROM books WHERE id = 3").single['blocked'],
      1,
    );
    expect(
      db.select("SELECT work_key FROM books WHERE id = 5").single['work_key'],
      '书5',
    );
    // A later pass probes only past the highest id and drops vanished books.
    calls.clear();
    await ix.probeNew();
    expect(calls.first.$1, 13);
  });

  test('a site that stops answering ends the walk with an error', () async {
    final db = openMemoryDatabase();
    var probed = 0;
    final ix = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (a, b) async* {
        for (var id = a; id <= b; id++) {
          probed++;
          yield id <= 3
              ? ProbeEntry(id: id, title: '书$id', author: '作者')
              : ProbeEntry(id: id, error: 'connection refused');
        }
      },
      batchSize: 5,
      missStop: 6,
    );
    await ix.ensureFresh();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.error, contains('連續'));
    expect(probed, lessThanOrEqualTo(15));
    expect(ix.status.bookCount, 3);
  });

  test('the status tells a rate limit from any other failure', () async {
    final db = openMemoryDatabase();
    Object failure = const EngineException('請稍後再試', code: rateLimitedCode);
    final ix = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (a, b) => Stream.error(failure),
      batchSize: 5,
      missStop: 6,
    );
    await ix.ensureFresh();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.rateLimited, isTrue);
    failure = StateError('請稍後再試');
    await ix.ensureFresh();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.rateLimited, isFalse);
  });

  test('an id that errored once is probed again and stored', () async {
    final db = openMemoryDatabase();
    final attempts = <int, int>{};
    final ix = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (a, b) async* {
        for (var id = a; id <= b; id++) {
          attempts[id] = (attempts[id] ?? 0) + 1;
          yield id > 6
              ? ProbeEntry(id: id, missing: true)
              : id == 3 && attempts[id] == 1
              ? ProbeEntry(id: id, error: 'timeout')
              : ProbeEntry(id: id, title: '书$id', author: '作者');
        }
      },
      batchSize: 5,
      missStop: 6,
    );
    await ix.buildFull();
    expect(ix.status.state, IndexState.idle);
    expect(attempts[3], 2);
    expect(db.select('SELECT 1 FROM books WHERE id = 3'), isNotEmpty);
  });

  test(
    'a book found missing is deleted only when found missing again',
    () async {
      final db = openMemoryDatabase();
      var gone = false;
      final ix = ProbeIndexer(
        db,
        source: 'wenku8',
        probe: (a, b) async* {
          for (var id = a; id <= b; id++) {
            yield id > 6 || (gone && id == 5)
                ? ProbeEntry(id: id, missing: true)
                : ProbeEntry(id: id, title: '书$id', author: '作者');
          }
        },
        batchSize: 5,
        missStop: 6,
        missingGrace: Duration.zero,
      );
      await ix.buildFull();
      gone = true;
      await ix.buildFull();
      // The first miss only marks the book; search still finds it.
      expect(
        db
            .select('SELECT missing_at FROM books WHERE id = 5')
            .single['missing_at'],
        isNotNull,
      );
      await ix.buildFull();
      expect(db.select('SELECT 1 FROM books WHERE id = 5'), isEmpty);

      // A book that comes back is no longer marked.
      gone = false;
      await ix.buildFull();
      gone = true;
      await ix.buildFull();
      gone = false;
      await ix.buildFull();
      expect(
        db
            .select('SELECT missing_at FROM books WHERE id = 5')
            .single['missing_at'],
        isNull,
      );
    },
  );

  test('updateRank orders newer dates first', () {
    expect(updateRank('2026-11-25'), lessThan(updateRank('2025-01-01')));
    expect(updateRank(''), 100000000);
  });

  test('a probe that reports no id at all ends the walk', () async {
    final db = openMemoryDatabase();
    var calls = 0;
    final ix = ProbeIndexer(
      db,
      source: 'wenku8',
      probe: (a, b) {
        // Ends a walk that would otherwise never stop.
        if (++calls > 20) return Stream.error(StateError('kept walking'));
        return const Stream.empty();
      },
      batchSize: 5,
      missStop: 6,
    );
    await ix.ensureFresh();
    expect(ix.status.state, IndexState.error);
    expect(ix.status.error, contains('沒有回報任何書號'));
    expect(calls, 1);
  });
}
