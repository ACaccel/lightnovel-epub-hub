import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/follow/follow_checker.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

NovelInfo _novel(int id, {bool blocked = false}) => NovelInfo(
  id: id,
  title: '书$id',
  author: '',
  status: '',
  tags: const [],
  publisher: null,
  description: null,
  coverUrl: null,
  volumes: [VolumeInfo('第1卷', 3, 'k$id')],
  blocked: blocked,
);

void main() {
  late Database db;
  late Directory dataDir;
  late JobRunner runner;

  setUp(() {
    db = openMemoryDatabase();
    dataDir = Directory.systemTemp.createTempSync('follow_test');
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: const JobCommand('false'),
      engineDir: (_) => dataDir.path,
    );
    for (final (source, id) in [
      ('bilinovel', 1),
      ('bilinovel', 2),
      ('wenku8', 3),
    ]) {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title) VALUES (?, ?, ?)',
        [source, id, '书$id'],
      );
    }
  });

  tearDown(() async {
    // Auto-downloads start jobs; their logs must be closed before the
    // directory goes, which Windows refuses while a file is open.
    for (var i = 0; i < 100 && runner.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    db.close();
    dataDir.deleteSync(recursive: true);
  });

  test('checks sources side by side and reports progress', () async {
    final calls = <String>[];
    late FollowChecker checker;
    checker = FollowChecker(
      db,
      fetchNovel: (source, id) async {
        calls.add('$source/$id');
        return _novel(id);
      },
      runner: runner,
      spacing: const Duration(milliseconds: 200),
    );

    final pass = checker.checkAll();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // The wenku8 book does not wait behind the second bilinovel one.
    expect(calls, ['bilinovel/1', 'wenku8/3']);
    expect(checker.progress, (done: 2, total: 3));
    expect(checker.isRunning, isTrue);

    await pass;
    expect(calls, ['bilinovel/1', 'wenku8/3', 'bilinovel/2']);
    expect(checker.progress, (done: 3, total: 3));
    expect(checker.isRunning, isFalse);
    expect(
      db.select('SELECT 1 FROM follows WHERE new_volumes = \'["第1卷"]\''),
      hasLength(3),
    );
  });

  test('a withdrawn book reports no new volumes and downloads none', () async {
    db.execute('UPDATE follows SET auto_download = 1');
    final checker = FollowChecker(
      db,
      fetchNovel: (source, id) async => _novel(id, blocked: id == 3),
      runner: runner,
      spacing: Duration.zero,
    );
    await checker.checkAll();

    final row = db.select('SELECT * FROM follows WHERE book_id = 3').single;
    expect(row['has_update'], 0);
    expect(row['new_volumes'], '[]');
    expect(row['update_summary'], '此來源已下架');
    expect(db.select("SELECT 1 FROM jobs WHERE source = 'wenku8'"), isEmpty);
    expect(
      db.select("SELECT 1 FROM jobs WHERE source = 'bilinovel'"),
      hasLength(2),
    );
  });
}
