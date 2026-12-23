import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:lightnovel_epub_hub/update/app_update.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/permissions.dart';

final _feed = Uri.parse('https://example.test/releases/latest');
final _zipUrl = Uri.parse('https://example.test/app-0.2.0.zip');

/// A release zip as build-windows.ps1 makes it.
List<int> releaseZip({
  String version = '0.2.0',
  Map<String, String> extra = const {},
  bool complete = true,
}) {
  final archive = Archive();
  void add(String name, String text) =>
      archive.addFile(ArchiveFile.bytes(name, utf8.encode(text)));
  add('lightnovel-epub-hub/lightnovel-epub-hub.exe', 'exe');
  if (complete) add('lightnovel-epub-hub/bin/server.exe', 'server');
  add('lightnovel-epub-hub/VERSION', '$version\r\n');
  extra.forEach(add);
  return ZipEncoder().encode(archive);
}

Map<String, Object?> feedJson(
  List<int> zip, {
  String? digest,
  bool asset = true,
}) => {
  'tag_name': 'v0.2.0',
  'body': '- 新功能',
  'html_url': 'https://example.test/releases/v0.2.0',
  'assets': [
    if (asset)
      {
        'name': 'lightnovel-epub-hub-0.2.0-windows-x64.zip',
        'size': zip.length,
        'digest': digest ?? 'sha256:${sha256.convert(zip)}',
        'browser_download_url': '$_zipUrl',
      },
  ],
};

void main() {
  late Database db;
  late Directory root;
  late JobRunner runner;
  late List<String> announced;

  setUp(() {
    db = openMemoryDatabase();
    root = Directory.systemTemp.createTempSync('app_update_test');
    Directory(p.join(root.path, 'data')).createSync();
    runner = JobRunner(
      db,
      dataDir: p.join(root.path, 'data'),
      // Never started: without an engine directory a job fails before
      // it spawns a process.
      command: const JobCommand('no-job-process'),
      engineDir: (_) => null,
    );
    announced = [];
  });

  tearDown(() {
    db.close();
    root.deleteSync(recursive: true);
  });

  AppUpdater updater({
    required List<int> zip,
    Map<String, Object?>? feed,
    String current = '0.1.0',
    bool Function()? busy,
    Future<void> Function(http.Request req)? hold,
    Duration responseTimeout = const Duration(seconds: 30),
  }) => AppUpdater(
    db,
    bundleRoot: root.path,
    dataDir: p.join(root.path, 'data'),
    current: current,
    runner: runner,
    busy: busy ?? () => false,
    announce: announced.add,
    feed: _feed,
    responseTimeout: responseTimeout,
    client: MockClient((req) async {
      await hold?.call(req);
      if (req.url == _feed) {
        return http.Response.bytes(
          utf8.encode(jsonEncode(feed ?? feedJson(zip))),
          200,
        );
      }
      if (req.url == _zipUrl) return http.Response.bytes(zip, 200);
      return http.Response('', 404);
    }),
  );

  Future<void> settle(AppUpdater u) async {
    for (var i = 0; i < 200 && u.status()['state'] == 'downloading'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('finds a newer release and its zip', () async {
    final u = updater(zip: releaseZip());
    expect(u.status()['available'], isFalse);
    await u.check();
    final s = u.status();
    expect(s['latest'], '0.2.0');
    expect(s['available'], isTrue);
    expect(s['canInstall'], isTrue);
    expect(s['notes'], '- 新功能');
    expect(s['pageUrl'], 'https://example.test/releases/v0.2.0');
  });

  test('the same or an older release is not offered', () async {
    final u = updater(zip: releaseZip(), current: '0.2.0');
    await u.check();
    expect(u.status()['available'], isFalse);
    expect(u.startDownload, throwsA(isA<AppUpdateException>()));
  });

  test('a release without a verifiable zip is manual only', () async {
    final zip = releaseZip();
    final u = updater(zip: zip, feed: feedJson(zip, asset: false));
    await u.check();
    expect(u.status()['available'], isTrue);
    expect(u.status()['canInstall'], isFalse);
    expect(u.startDownload, throwsA(isA<AppUpdateException>()));
  });

  test('a development build checks only when asked', () async {
    var requests = 0;
    final u = AppUpdater(
      db,
      bundleRoot: root.path,
      dataDir: p.join(root.path, 'data'),
      current: '0.0.0',
      runner: runner,
      busy: () => false,
      announce: announced.add,
      feed: _feed,
      client: MockClient((_) async {
        requests++;
        return http.Response('{}', 500);
      }),
    );
    await u.checkIfDue();
    expect(requests, 0);
    await expectLater(u.check(), throwsA(isA<AppUpdateException>()));
    expect(u.status()['error'], contains('HTTP 500'));
  });

  test('downloads, verifies and stages the release', () async {
    final u = updater(zip: releaseZip());
    await u.check();
    u.startDownload();
    await settle(u);
    expect(u.status()['state'], 'ready', reason: '${u.status()['error']}');
    expect(
      File(p.join(u.stagedRoot, 'bin', 'server.exe')).readAsStringSync(),
      'server',
    );
    expect(File(p.join(u.updateDir, 'download.zip')).existsSync(), isFalse);
  });

  for (final (name, zip, digest, error) in [
    ('a wrong hash', releaseZip(), 'sha256:${'0' * 64}', '雜湊值不符'),
    ('a missing file', releaseZip(complete: false), null, 'bin/server.exe'),
    ('another version', releaseZip(version: '0.1.9'), null, '版本號'),
  ]) {
    test('refuses $name and cleans up', () async {
      final u = updater(
        zip: zip,
        feed: feedJson(zip, digest: digest),
      );
      await u.check();
      u.startDownload();
      await settle(u);
      expect(u.status()['state'], 'idle');
      expect(u.status()['error'], contains(error));
      expect(Directory(u.stagedDir).existsSync(), isFalse);
    });
  }

  // Entry name, and where it would land relative to the update folder
  // (null: an absolute path, checked by the refusal alone).
  for (final (entry, outside) in [
    ('../evil.txt', 'evil.txt'),
    (r'..\evil.txt', 'evil.txt'),
    ('lightnovel-epub-hub/../../evil.txt', 'evil.txt'),
    ('/evil.txt', null),
    ('C:/evil.txt', null),
    ('lightnovel-epub-hub/VERSION:stream', null),
  ]) {
    test('refuses the zip entry $entry', () async {
      final zip = releaseZip(extra: {entry: 'x'});
      final u = updater(zip: zip);
      await u.check();
      u.startDownload();
      await settle(u);
      expect(u.status()['state'], 'idle');
      expect(u.status()['error'], contains('不安全的路徑'));
      expect(Directory(u.stagedDir).existsSync(), isFalse);
      if (outside != null) {
        expect(File(p.join(u.updateDir, outside)).existsSync(), isFalse);
      }
    });
  }

  test('a download cannot start while a check runs', () async {
    final zip = releaseZip();
    Completer<void>? gate;
    final u = updater(
      zip: zip,
      hold: (req) async {
        if (req.url == _feed) await gate?.future;
      },
    );
    await u.check();
    gate = Completer<void>();
    final checking = u.check();
    expect(u.status()['state'], 'checking');
    expect(u.startDownload, throwsA(isA<AppUpdateException>()));
    gate.complete();
    await checking;
    expect(u.status()['state'], 'idle');
  });

  test('a check during a download leaves it running', () async {
    final zip = releaseZip();
    final gate = Completer<void>();
    final u = updater(
      zip: zip,
      hold: (req) async {
        if (req.url == _zipUrl) await gate.future;
      },
    );
    await u.check();
    u.startDownload();
    await u.check();
    expect(u.status()['state'], 'downloading');
    // A second request neither restarts nor disturbs it.
    u.startDownload();
    gate.complete();
    await settle(u);
    expect(u.status()['state'], 'ready', reason: '${u.status()['error']}');
  });

  test('asks for the zip as a file, and gives up on no answer', () async {
    final zip = releaseZip();
    final accepts = <Uri, String?>{};
    final u = updater(
      zip: zip,
      responseTimeout: const Duration(milliseconds: 50),
      hold: (req) async {
        accepts[req.url] = req.headers['Accept'];
        if (req.url == _zipUrl) await Completer<void>().future;
      },
    );
    await u.check();
    u.startDownload();
    await settle(u);
    expect(accepts[_feed], 'application/vnd.github+json');
    expect(accepts[_zipUrl], 'application/octet-stream');
    expect(u.status()['state'], 'idle');
    expect(u.status()['error'], contains('逾時'));
  });

  test('apply pauses downloads, backs up and asks the window', () async {
    final u = updater(zip: releaseZip());
    await expectLater(u.apply(), throwsA(isA<AppUpdateException>()));
    await u.check();
    u.startDownload();
    await settle(u);
    await u.apply();
    expect(runner.queuePaused, isTrue);
    expect(File(u.databaseBackup).existsSync(), isTrue);
    expect(announced, ['update-ready ${u.stagedRoot}']);
    expect(u.status()['state'], 'applying');

    // The backup is taken before the version mark, so an old version
    // restored from it reports no update but resumes the queue.
    final backup = sqlite3.open(u.databaseBackup);
    final keys = {
      for (final r in backup.select(
        "SELECT key FROM kv WHERE key LIKE 'appUpdate.%'",
      ))
        r['key'],
    };
    backup.close();
    expect(keys, contains('appUpdate.resume'));
    expect(keys, isNot(contains('appUpdate.from')));

    // The new version starts.
    final next = updater(zip: releaseZip(), current: '0.2.0')..onStart();
    expect(runner.queuePaused, isFalse);
    expect(next.summary()['updatedFrom'], '0.1.0');
    final again = updater(zip: releaseZip(), current: '0.2.0')..onStart();
    expect(again.summary()['updatedFrom'], isNull);
  });

  test('a queue the user paused stays paused after the update', () async {
    runner.pauseQueue();
    final u = updater(zip: releaseZip());
    await u.check();
    u.startDownload();
    await settle(u);
    await u.apply();
    updater(zip: releaseZip(), current: '0.2.0').onStart();
    expect(runner.queuePaused, isTrue);
  });

  test('apply refuses a staged release that lost files', () async {
    final u = updater(zip: releaseZip());
    await u.check();
    u.startDownload();
    await settle(u);
    File(p.join(u.stagedRoot, 'bin', 'server.exe')).deleteSync();
    await expectLater(
      u.apply(),
      throwsA(
        isA<AppUpdateException>().having(
          (e) => e.message,
          'message',
          contains('bin/server.exe'),
        ),
      ),
    );
    expect(announced, isEmpty);
    expect(runner.queuePaused, isFalse);
    expect(u.status()['state'], 'idle');
    expect(Directory(u.stagedDir).existsSync(), isFalse);
  });

  test(
    'a failed backup cancels the update and resumes downloads',
    () async {
      final u = updater(zip: releaseZip());
      await u.check();
      u.startDownload();
      await settle(u);
      // The backup cannot be written; nothing else in the folder changes.
      Process.runSync('chmod', ['555', u.updateDir]);
      addTearDown(() => Process.runSync('chmod', ['755', u.updateDir]));
      await expectLater(
        u.apply(),
        throwsA(
          isA<AppUpdateException>().having(
            (e) => e.message,
            'message',
            contains('備份資料庫'),
          ),
        ),
      );
      expect(announced, isEmpty);
      expect(runner.queuePaused, isFalse);
      expect(
        db.select("SELECT 1 FROM kv WHERE key LIKE 'appUpdate.resume'"),
        isEmpty,
      );
      expect(u.status()['state'], 'ready');
    },
    testOn: '!windows',
    skip: permissionTestSkip,
  );

  test('apply waits for an import or a library move', () async {
    final u = updater(zip: releaseZip(), busy: () => true);
    await u.check();
    u.startDownload();
    await settle(u);
    await expectLater(u.apply(), throwsA(isA<AppUpdateException>()));
    expect(u.status()['state'], 'ready');
    expect(announced, isEmpty);
  });

  test('the automatic check can be turned off', () async {
    var requests = 0;
    final zip = releaseZip();
    final u = AppUpdater(
      db,
      bundleRoot: root.path,
      dataDir: p.join(root.path, 'data'),
      current: '0.1.0',
      runner: runner,
      busy: () => false,
      announce: announced.add,
      feed: _feed,
      client: MockClient((_) async {
        requests++;
        return http.Response.bytes(utf8.encode(jsonEncode(feedJson(zip))), 200);
      }),
    );
    u.autoCheck = false;
    await u.checkIfDue();
    expect(requests, 0);
    u.autoCheck = true;
    await u.checkIfDue();
    await u.checkIfDue();
    expect(requests, 1, reason: 'once a day');
  });
}
