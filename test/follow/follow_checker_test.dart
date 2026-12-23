import 'dart:async';
import 'dart:io';

import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/follow/follow_checker.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// Job stand-in for the auto-downloads the checks start: it reports nothing
/// and ends, so the job settles without an engine.
const _jobProgram = 'void main() {}';

NovelInfo _novel(
  int id, {
  bool blocked = false,
  String? title,
  List<VolumeInfo>? volumes,
}) => NovelInfo(
  id: id,
  title: title ?? '书$id',
  author: '',
  status: '',
  tags: const [],
  publisher: null,
  description: null,
  coverUrl: null,
  volumes: volumes ?? [VolumeInfo('第1卷', 3, 'k$id')],
  blocked: blocked,
);

void main() {
  late List<String> jobProgram;
  setUpAll(() async => jobProgram = await dartProgram(_jobProgram));

  late Database db;
  late Directory dataDir;
  late JobRunner runner;

  setUp(() {
    db = openMemoryDatabase();
    dataDir = Directory.systemTemp.createTempSync('follow_test');
    runner = JobRunner(
      db,
      dataDir: dataDir.path,
      command: JobCommand(jobProgram.first, jobProgram.skip(1).toList()),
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
    // The first bilinovel book is held until the wenku8 one was fetched.
    final release = Completer<void>();
    final wenku8Fetched = Completer<void>();
    final checker = FollowChecker(
      db,
      fetchNovel: (source, id) async {
        calls.add('$source/$id');
        if (id == 1) await release.future;
        if (id == 3) wenku8Fetched.complete();
        return _novel(id);
      },
      runner: runner,
      spacing: Duration.zero,
    );

    final pass = checker.checkAll();
    await wenku8Fetched.future;
    await pumpEventQueue();
    // The wenku8 book does not wait behind the bilinovel ones.
    expect(calls, ['bilinovel/1', 'wenku8/3']);
    expect(checker.progress, (done: 1, total: 3));
    expect(checker.isRunning, isTrue);

    release.complete();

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

  group('one work in two sources', () {
    // bilinovel 10 and wenku8 20 are the same work; 第3卷 is new on both.
    const bili = [
      VolumeInfo('第一卷', 3, 'b1'),
      VolumeInfo('第二卷', 3, 'b2'),
      VolumeInfo('第三卷', 3, 'b3'),
    ];
    const wenku = [
      VolumeInfo('第一卷', 3, 'w1'),
      VolumeInfo('第二卷', 3, 'w2'),
      VolumeInfo('第三卷', 3, 'w3'),
    ];
    NovelInfo site(String source, int id) =>
        _novel(id, title: '同一部', volumes: source == 'bilinovel' ? bili : wenku);

    void book(String source, int id) => db.execute(
      'INSERT INTO books (source, id, title, title_norm, author, '
      "author_norm, work_key, indexed_at) VALUES (?, ?, '同一部', '同一部', "
      "'作者', '作者', '同一部', 'x')",
      [source, id],
    );

    void downloaded(String source, int id, String volume, String key) =>
        db.execute(
          'INSERT INTO downloads (source, book_id, book_title, volume_name, '
          'volume_key, chapter_count, variant, file_path, created_at) '
          "VALUES (?, ?, '同一部', ?, ?, 3, 'tw', ?, 'x')",
          [source, id, volume, key, '$source-$volume.epub'],
        );

    Map<String, Object?> follow(String source) =>
        db.select('SELECT * FROM follows WHERE source = ?', [source]).single;

    setUp(() {
      db.execute('DELETE FROM follows');
      book('bilinovel', 10);
      book('wenku8', 20);
      downloaded('bilinovel', 10, '第一卷', 'b1');
      downloaded('bilinovel', 10, '第二卷', 'b2');
    });

    test('volumes downloaded from another source are not new, and a new '
        'volume is reported and downloaded once', () async {
      for (final (source, id) in [('bilinovel', 10), ('wenku8', 20)]) {
        db.execute(
          'INSERT INTO follows (source, book_id, book_title, auto_download, '
          "traditional) VALUES (?, ?, '同一部', 1, 1)",
          [source, id],
        );
      }
      final checker = FollowChecker(
        db,
        fetchNovel: (source, id) async => site(source, id),
        runner: runner,
        spacing: Duration.zero,
      );
      await checker.checkAll();

      expect(follow('bilinovel')['new_volumes'], '["第三卷"]');
      expect(follow('wenku8')['new_volumes'], '[]');
      expect(follow('wenku8')['has_update'], 0);
      final jobs = db.select('SELECT source FROM jobs');
      expect([for (final j in jobs) j['source']], ['bilinovel']);
    });

    test('a source that is not followed still counts its downloads', () async {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, traditional) '
        "VALUES ('wenku8', 20, '同一部', 1)",
      );
      final calls = <String>[];
      final checker = FollowChecker(
        db,
        fetchNovel: (source, id) async {
          calls.add('$source/$id');
          return site(source, id);
        },
        runner: runner,
        spacing: Duration.zero,
      );
      await checker.checkAll();

      expect(calls, ['wenku8/20', 'bilinovel/10']);
      expect(follow('wenku8')['new_volumes'], '["第三卷"]');
    });

    test('without the other source it reports as before', () async {
      db.execute(
        'INSERT INTO follows (source, book_id, book_title, traditional) '
        "VALUES ('wenku8', 20, '同一部', 1)",
      );
      final checker = FollowChecker(
        db,
        fetchNovel: (source, id) async =>
            source == 'wenku8' ? site(source, id) : throw 'offline',
        runner: runner,
        spacing: Duration.zero,
      );
      await checker.checkAll();

      expect(follow('wenku8')['new_volumes'], '["第一卷","第二卷","第三卷"]');
    });
  });
}
