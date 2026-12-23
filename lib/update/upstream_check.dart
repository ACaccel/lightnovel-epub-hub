import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';

/// One engine's upstream project and the version of it that is built in.
class UpstreamTarget {
  /// The engine's id.
  final String engine;

  /// The engine's display name.
  final String name;

  /// The project's page, from the engine's manifest (`upstream.repo`).
  final String repo;

  /// The pinned release tag or commit; `unknown` when the build did not
  /// record one.
  final String current;

  const UpstreamTarget({
    required this.engine,
    required this.name,
    required this.repo,
    required this.current,
  });

  /// Whether the engine is pinned to a commit rather than a release tag;
  /// its newest version is then the head of the default branch.
  bool get _byCommit => _commit.hasMatch(current);

  /// Where the newest version is read from, or null when [repo] is not a
  /// GitHub project, the only kind this check can ask.
  Uri? get _feed {
    final m = _githubRepo.firstMatch(repo);
    if (m == null) return null;
    final path = '/repos/${m[1]}/${m[2]}';
    return _byCommit
        ? Uri.https('api.github.com', '$path/commits', {'per_page': '1'})
        : Uri.https('api.github.com', '$path/tags', {'per_page': '20'});
  }
}

final _githubRepo = RegExp(
  r'^https://github\.com/([\w.-]+)/([\w.-]+?)(?:\.git)?/?$',
);
final _commit = RegExp(r'^[0-9a-f]{40}$');

/// Daily lookup of the newest upstream version of every engine that names
/// its project (server build only; the Windows build checks its own releases
/// in app_update.dart). Results are cached in the kv table.
class UpstreamCheck {
  final Database db;
  final List<UpstreamTarget> targets;
  final bool enabled;
  final http.Client _http;

  UpstreamCheck(
    this.db, {
    required this.targets,
    required this.enabled,
    http.Client? client,
  }) : _http = client ?? http.Client();

  /// The first engine's state at the top level, which the UI's notice
  /// reads, and every engine's under `engines`.
  Map<String, Object?> status() => {
    ...(targets.isEmpty
        ? const {
            'current': 'unknown',
            'latest': null,
            'updateAvailable': false,
            'checkedAt': null,
          }
        : _status(targets.first)),
    'engines': {
      for (final t in targets)
        t.engine: {'name': t.name, 'repo': t.repo, ..._status(t)},
    },
  };

  Map<String, Object?> _status(UpstreamTarget t) {
    final latest = kvGet(db, _latestKey(t));
    return {
      'current': t.current,
      'latest': latest,
      'updateAvailable':
          latest != null &&
          (t._byCommit
              ? latest != t.current
              // A build without a pinned tag ('unknown') cannot be behind
              // one.
              : _versionParts(t.current) != null &&
                    compareVersions(latest, t.current) > 0),
      'checkedAt': kvGet(db, _checkedKey(t)),
    };
  }

  /// Looks up every engine whose last lookup is a day old; one that fails
  /// is tried again at the next call, without holding up the others.
  Future<void> checkIfDue() async {
    if (!enabled) return;
    for (final t in targets) {
      final feed = t._feed;
      if (feed == null) continue;
      final at = DateTime.tryParse(kvGet(db, _checkedKey(t)) ?? '');
      if (at != null &&
          DateTime.now().toUtc().difference(at) < const Duration(hours: 24)) {
        continue;
      }
      try {
        final latest = await _latest(t, feed);
        if (latest == null) continue;
        kvSet(db, _latestKey(t), latest);
        kvSet(db, _checkedKey(t), nowIso());
      } on IOException catch (e) {
        _failed(t, e);
      } on http.ClientException catch (e) {
        _failed(t, e);
      } on TimeoutException catch (e) {
        _failed(t, e);
      } on FormatException catch (e) {
        _failed(t, e);
      }
    }
  }

  /// Network trouble, or an answer in another shape, only delays the notice;
  /// it is logged so that a check that never succeeds is noticed. Anything
  /// else is a bug and is not caught.
  static void _failed(UpstreamTarget t, Object error) =>
      stderr.writeln('upstream check of ${t.engine} failed: $error');

  /// The newest version [feed] lists, or null when it lists none. Throws a
  /// [FormatException] when the answer is not the expected JSON.
  Future<String?> _latest(UpstreamTarget t, Uri feed) async {
    final res = await _http
        .get(feed, headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw FormatException('HTTP ${res.statusCode} from $feed');
    }
    final body = jsonDecode(res.body);
    if (body is! List) throw const FormatException('the answer is not a list');
    String field(Object? item, String name) {
      final value = item is Map ? item[name] : null;
      return value is String
          ? value
          : throw FormatException('an entry has no $name');
    }

    if (t._byCommit) {
      final head = body.isEmpty ? null : field(body.first, 'sha');
      return head != null && _commit.hasMatch(head) ? head : null;
    }
    final tags = [
      for (final item in body)
        if (_versionParts(field(item, 'name')) != null) field(item, 'name'),
    ]..sort(compareVersions);
    return tags.isEmpty ? null : tags.last;
  }

  static String _latestKey(UpstreamTarget t) => 'upstream.${t.engine}.latest';
  static String _checkedKey(UpstreamTarget t) =>
      'upstream.${t.engine}.checked_at';
}

List<int>? _versionParts(String tag) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(tag);
  return m == null ? null : [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
}

/// Compares `v1.2.3`-style tags; unparsable tags sort first.
int compareVersions(String a, String b) {
  final pa = _versionParts(a), pb = _versionParts(b);
  if (pa == null || pb == null) {
    return (pa == null ? 0 : 1) - (pb == null ? 0 : 1);
  }
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}
