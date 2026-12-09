import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/update/upstream_check.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;

  setUp(() => db = openMemoryDatabase());
  tearDown(() => db.close());

  UpstreamCheck check(
    Future<http.Response> Function(http.Request) handler, {
    bool enabled = true,
    String current = 'v0.2.52',
  }) => UpstreamCheck(
    db,
    current: current,
    enabled: enabled,
    client: MockClient(handler),
  );

  http.Response tags(List<String> names) => http.Response(
    jsonEncode([
      for (final n in names) {'name': n},
    ]),
    200,
  );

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
      expect(requests.single.url.host, 'api.github.com');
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
    final c = check((_) async => tags(['v0.3.0']), current: 'unknown');
    await c.checkIfDue();
    expect(c.status()['latest'], 'v0.3.0');
    expect(c.status()['updateAvailable'], false);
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
    db.execute("UPDATE kv SET value = ? WHERE key = 'upstream.checked_at'", [
      DateTime.now()
          .toUtc()
          .subtract(const Duration(hours: 25))
          .toIso8601String(),
    ]);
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
}
