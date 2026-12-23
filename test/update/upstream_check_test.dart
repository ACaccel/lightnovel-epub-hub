import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/update/upstream_check.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _commitA = 'abf6dff386c84e8d0cf84fb30cc857014146a82c';
const _commitB = '0123456789abcdef0123456789abcdef01234567';

void main() {
  late Database db;

  setUp(() => db = openMemoryDatabase());
  tearDown(() => db.close());

  UpstreamTarget tagged([String current = 'v0.2.52']) => UpstreamTarget(
    engine: 'bilinovel',
    name: 'montaro2017/bili_novel_packer',
    repo: 'https://github.com/Montaro2017/bili_novel_packer',
    current: current,
  );

  UpstreamTarget pinned([String current = _commitA]) => UpstreamTarget(
    engine: 'wenku8',
    name: 'mojimoon/wenku8',
    repo: 'https://github.com/mojimoon/wenku8',
    current: current,
  );

  UpstreamCheck check(
    Future<http.Response> Function(http.Request) handler, {
    bool enabled = true,
    List<UpstreamTarget>? targets,
  }) => UpstreamCheck(
    db,
    targets: targets ?? [tagged()],
    enabled: enabled,
    client: MockClient(handler),
  );

  http.Response tags(List<String> names) => http.Response(
    jsonEncode([
      for (final n in names) {'name': n},
    ]),
    200,
  );

  http.Response commits(List<String> hashes) => http.Response(
    jsonEncode([
      for (final h in hashes) {'sha': h},
    ]),
    200,
  );

  Map<String, Object?> engine(UpstreamCheck c, String id) =>
      (c.status()['engines'] as Map)[id] as Map<String, Object?>;

  test('compareVersions orders numerically and ignores the v prefix', () {
    expect(compareVersions('v0.2.10', 'v0.2.9'), greaterThan(0));
    expect(compareVersions('0.3.0', 'v0.2.99'), greaterThan(0));
    expect(compareVersions('v1.0.0', '1.0.0'), 0);
    expect(compareVersions('v0.2.52', 'v0.10.0'), lessThan(0));
    // Unparsable tags sort first.
    expect(compareVersions('nightly', 'v0.0.1'), lessThan(0));
    expect(compareVersions('v0.0.1', 'nightly'), greaterThan(0));
    expect(compareVersions('a', 'b'), 0);
  });

  test(
    'stores the newest release tag and reports an available update',
    () async {
      final requests = <http.Request>[];
      final c = check((req) async {
        requests.add(req);
        return tags(['v0.2.9', 'v0.2.52', 'v0.3.1', 'v0.3.0', 'beta', 'v1.2']);
      });
      expect(c.status()['updateAvailable'], false);
      await c.checkIfDue();
      // The address comes from the engine's manifest.
      expect(
        requests.single.url.toString(),
        'https://api.github.com/repos/Montaro2017/bili_novel_packer/tags'
        '?per_page=20',
      );
      expect(requests.single.headers['Accept'], contains('github'));
      final s = c.status();
      expect(s['latest'], 'v0.3.1');
      expect(s['current'], 'v0.2.52');
      expect(s['updateAvailable'], true);
      expect(DateTime.tryParse(s['checkedAt'] as String), isNotNull);
    },
  );

  test('no update when current is the newest', () async {
    final c = check((_) async => tags(['v0.2.52', 'v0.2.51']));
    await c.checkIfDue();
    expect(c.status()['latest'], 'v0.2.52');
    expect(c.status()['updateAvailable'], false);
  });

  test('a build without a pinned tag never reports an update', () async {
    final c = check(
      (_) async => tags(['v0.3.0']),
      targets: [tagged('unknown')],
    );
    await c.checkIfDue();
    expect(c.status()['latest'], 'v0.3.0');
    expect(c.status()['updateAvailable'], false);
  });

  test('every engine with an upstream project is checked', () async {
    final asked = <String>[];
    final c = check((req) async {
      asked.add(req.url.path);
      return req.url.path.endsWith('/tags')
          ? tags(['v0.2.52'])
          : commits([_commitB, _commitA]);
    }, targets: [tagged(), pinned()]);
    await c.checkIfDue();
    expect(asked, [
      '/repos/Montaro2017/bili_novel_packer/tags',
      '/repos/mojimoon/wenku8/commits',
    ]);
    // The top level stays the first engine's, which the UI's notice reads.
    final s = c.status();
    expect(s['current'], 'v0.2.52');
    expect(s['updateAvailable'], false);
    expect((s['engines'] as Map).keys, ['bilinovel', 'wenku8']);
    expect(engine(c, 'bilinovel')['updateAvailable'], false);
    // An engine pinned to a commit is behind when the branch head differs.
    expect(engine(c, 'wenku8'), {
      'name': 'mojimoon/wenku8',
      'repo': 'https://github.com/mojimoon/wenku8',
      'current': _commitA,
      'latest': _commitB,
      'updateAvailable': true,
      'checkedAt': isA<String>(),
    });
  });

  test('an engine at the branch head has no update', () async {
    final c = check((_) async => commits([_commitA]), targets: [pinned()]);
    await c.checkIfDue();
    expect(c.status()['latest'], _commitA);
    expect(c.status()['updateAvailable'], false);
  });

  test('one engine failing does not hold up the others', () async {
    final c = check(
      (req) async => req.url.path.endsWith('/tags')
          ? http.Response('rate limited', 403)
          : commits([_commitB]),
      targets: [tagged(), pinned()],
    );
    await c.checkIfDue();
    expect(engine(c, 'bilinovel')['checkedAt'], isNull);
    expect(engine(c, 'wenku8')['latest'], _commitB);
  });

  test('a project that is not on GitHub is not asked about', () async {
    var calls = 0;
    final c = check(
      (_) async {
        calls++;
        return tags(['v9.9.9']);
      },
      targets: const [
        UpstreamTarget(
          engine: 'other',
          name: 'other',
          repo: 'https://example.org/other.git',
          current: 'v1.0.0',
        ),
      ],
    );
    await c.checkIfDue();
    expect(calls, 0);
    expect(c.status()['latest'], isNull);
  });

  test('without engines the status keeps its shape', () {
    final c = check((_) async => tags([]), targets: const []);
    expect(c.status(), {
      'current': 'unknown',
      'latest': null,
      'updateAvailable': false,
      'checkedAt': null,
      'engines': <String, Object?>{},
    });
  });

  test('a check done within a day is not repeated', () async {
    var calls = 0;
    final c = check((_) async {
      calls++;
      return tags(['v0.3.0']);
    });
    await c.checkIfDue();
    await c.checkIfDue();
    expect(calls, 1);
    db.execute(
      "UPDATE kv SET value = ? WHERE key = 'upstream.bilinovel.checked_at'",
      [
        DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 25))
            .toIso8601String(),
      ],
    );
    await c.checkIfDue();
    expect(calls, 2);
  });

  test('disabled checks never reach the network', () async {
    var calls = 0;
    final c = check((_) async {
      calls++;
      return tags(['v9.9.9']);
    }, enabled: false);
    await c.checkIfDue();
    expect(calls, 0);
    expect(c.status()['latest'], isNull);
  });

  test('failures leave the stored state alone and are retried later', () async {
    for (final handler in <Future<http.Response> Function(http.Request)>[
      (_) async => http.Response('rate limited', 403),
      (_) async => http.Response('not json', 200),
      (_) async => http.Response('{"message":"x"}', 200),
      // An answer in another shape, which used to fail a cast.
      (_) async => http.Response('[{"name": 5}]', 200),
      (_) async => http.Response('["v1.0.0"]', 200),
      (_) async => throw http.ClientException('offline'),
      (_) async => tags(['latest', 'v1']),
      (_) async => tags([]),
    ]) {
      final c = check(handler);
      await c.checkIfDue();
      expect(c.status()['latest'], isNull);
      expect(c.status()['checkedAt'], isNull);
    }
  });

  test('a bug in the check is not swallowed', () async {
    final c = check((_) async => throw StateError('bug'));
    await expectLater(c.checkIfDue(), throwsStateError);
  });
}
