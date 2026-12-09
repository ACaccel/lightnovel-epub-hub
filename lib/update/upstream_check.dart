import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';

const _tagsUrl =
    'https://api.github.com/repos/Montaro2017/bili_novel_packer/tags?per_page=20';

/// Daily lookup of the newest upstream release tag (server build only; the
/// Windows build checks its own releases in app_update.dart). Results are
/// cached in the kv table.
class UpstreamCheck {
  final Database db;
  final String current;
  final bool enabled;
  final http.Client _http;

  UpstreamCheck(
    this.db, {
    required this.current,
    required this.enabled,
    http.Client? client,
  }) : _http = client ?? http.Client();

  Map<String, Object?> status() {
    final latest = _kv('upstream.latest');
    return {
      'current': current,
      'latest': latest,
      // A build without a pinned tag ('unknown') cannot be behind one.
      'updateAvailable':
          latest != null &&
          _versionParts(current) != null &&
          compareVersions(latest, current) > 0,
      'checkedAt': _kv('upstream.checked_at'),
    };
  }

  Future<void> checkIfDue() async {
    if (!enabled) return;
    final at = DateTime.tryParse(_kv('upstream.checked_at') ?? '');
    if (at != null &&
        DateTime.now().toUtc().difference(at) < const Duration(hours: 24)) {
      return;
    }
    try {
      final res = await _http
          .get(
            Uri.parse(_tagsUrl),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return;
      final tags = (jsonDecode(res.body) as List)
          .map((t) => (t as Map)['name'] as String)
          .where((n) => _versionParts(n) != null)
          .toList();
      if (tags.isEmpty) return;
      tags.sort(compareVersions);
      _setKv('upstream.latest', tags.last);
      _setKv('upstream.checked_at', nowIso());
    } catch (_) {
      // Network trouble only delays the notice; retry on the next tick.
    }
  }

  String? _kv(String key) {
    final rows = db.select('SELECT value FROM kv WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void _setKv(String key, String value) => db.execute(
    'INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)',
    [key, value],
  );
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
