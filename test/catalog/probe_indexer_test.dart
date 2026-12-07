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

  test('updateRank orders newer dates first', () {
    expect(updateRank('2026-11-25'), lessThan(updateRank('2025-01-01')));
    expect(updateRank(''), 100000000);
  });
}
