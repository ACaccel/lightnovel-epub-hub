import 'dart:async';
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../catalog/source_indexer.dart';
import '../db.dart';
import '../engines/protocol.dart';
import '../sources/sources.dart';

/// A long-lived book per source that the daily check (and the post-build
/// smoke test) fetches; a site is unlikely to remove these.
const healthProbeBooks = {bilinovel: 1000, wenku8: 1};

/// Whether each source's site still works, so the UI can warn before the
/// user wonders why downloads fail.
///
/// Two kinds of evidence, so neither a one-off blip nor a quiet day decides:
/// - a daily check fetches a known book through the source's engine, and
///   is repeated every hour while the source is marked failing;
/// - everyday work reports its outcome: [threshold] failures within
///   [window] with no success in between mark the source failing, and any
///   success clears it.
///
/// Rate limits say the site answered, so they never count as failures.
class SourceHealth {
  final Database db;
  final List<String> sources;

  /// Throws when the source does not work.
  final Future<void> Function(String source) check;

  final int threshold;
  final Duration window;
  final Duration every;

  /// Wait before repeating a failed daily check, so a short network blip
  /// does not raise a warning.
  final Duration retryDelay;
  final DateTime Function() _now;

  final Map<String, _State> _states = {};
  final Map<String, String> _indexed = {};
  final Set<String> _checking = {};

  SourceHealth(
    this.db, {
    required this.sources,
    required this.check,
    this.threshold = 5,
    this.window = const Duration(hours: 24),
    this.every = const Duration(hours: 24),
    this.retryDelay = const Duration(minutes: 2),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    for (final source in sources) {
      final stored = kvGet(db, _key(source));
      _states[source] = stored == null
          ? _State()
          : _State.fromJson(jsonDecode(stored) as Map<String, Object?>);
    }
  }

  /// Per source: `ok`, `since` (when the state last changed), `reason`
  /// when failing, and `checkedAt` of the last daily check.
  Map<String, Object?> toJson() => {
    for (final MapEntry(:key, :value) in _states.entries)
      key: {
        'ok': value.ok,
        'since': value.since?.toUtc().toIso8601String(),
        if (!value.ok) 'reason': value.reason,
        'checkedAt': value.checkedAt?.toUtc().toIso8601String(),
      },
  };

  bool isOk(String source) => _states[source]?.ok ?? true;

  /// Runs the daily check of every source that is due; sources check in
  /// parallel and a check already running is not started again.
  Future<void> checkIfDue() => Future.wait([
    for (final source in sources)
      if (_due(source)) _check(source),
  ]);

  bool _due(String source) {
    final s = _states[source]!;
    if (_checking.contains(source)) return false;
    final last = s.checkedAt;
    if (last == null) return true;
    // While failing, every tick looks again so recovery shows within an hour.
    return !s.ok || _now().difference(last) >= every;
  }

  Future<void> _check(String source) async {
    _checking.add(source);
    try {
      Object? error = await _attempt(source);
      if (error != null && !isRateLimit(error)) {
        await Future<void>.delayed(retryDelay);
        error = await _attempt(source);
      }
      final s = _states[source]!..checkedAt = _now();
      if (error == null) {
        _healthy(source);
      } else if (!isRateLimit(error)) {
        _failing(source, errorText(error));
      } else {
        _save(source, s);
      }
    } finally {
      _checking.remove(source);
    }
  }

  Future<Object?> _attempt(String source) async {
    try {
      await check(source);
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Outcome of everyday work for [source]: null [error] for success.
  /// [rateLimited] marks a failure that was the site limiting the request
  /// rate (see [isRateLimit]), which is no verdict either way.
  void report(String source, {String? error, bool rateLimited = false}) {
    final s = _states[source];
    if (s == null) return;
    if (error == null) {
      _healthy(source);
      return;
    }
    if (rateLimited) return;
    final now = _now();
    s.failures
      ..removeWhere((t) => now.difference(t) > window)
      ..add(now);
    if (s.failures.length >= threshold) {
      _failing(source, error);
    } else {
      _save(source, s);
    }
  }

  /// Reads an indexer's outcome after its scheduled run: a failed crawl
  /// counts as one failure, a finished one as a success. Nothing changed
  /// since the last look (no run was due, or the same failure is still
  /// shown) says nothing.
  void observeIndexer(SourceIndexer indexer) {
    final status = indexer.status;
    final source = indexer.source;
    final seen =
        '${status.state.name}|${status.error}|${status.lastUpdated?.toIso8601String()}';
    final previous = _indexed[source];
    _indexed[source] = seen;
    if (previous == seen) return;
    // The first look after a start shows the last finished crawl, which may
    // be days old, so only a failure means something then.
    if (previous == null && status.state != IndexState.error) return;
    if (status.state == IndexState.error) {
      report(
        source,
        error: status.error ?? '書目更新失敗',
        rateLimited: status.rateLimited,
      );
    } else if (status.state == IndexState.idle) {
      report(source);
    }
  }

  void _healthy(String source) {
    final s = _states[source]!..failures.clear();
    if (!s.ok) {
      s
        ..ok = true
        ..since = _now()
        ..reason = null;
    }
    _save(source, s);
  }

  void _failing(String source, String reason) {
    final s = _states[source]!..reason = reason;
    if (s.ok) {
      s
        ..ok = false
        ..since = _now();
    }
    _save(source, s);
  }

  void _save(String source, _State s) =>
      kvSet(db, _key(source), jsonEncode(s.toJson()));

  static String _key(String source) => 'health.$source';
}

class _State {
  bool ok;
  DateTime? since;
  String? reason;
  DateTime? checkedAt;
  final List<DateTime> failures;

  _State({
    this.ok = true,
    this.since,
    this.reason,
    this.checkedAt,
    List<DateTime>? failures,
  }) : failures = failures ?? [];

  factory _State.fromJson(Map<String, Object?> j) => _State(
    ok: j['ok'] as bool? ?? true,
    since: _date(j['since']),
    reason: j['reason'] as String?,
    checkedAt: _date(j['checkedAt']),
    failures: [for (final t in (j['failures'] as List?) ?? const []) ?_date(t)],
  );

  Map<String, Object?> toJson() => {
    'ok': ok,
    'since': since?.toUtc().toIso8601String(),
    'reason': reason,
    'checkedAt': checkedAt?.toUtc().toIso8601String(),
    'failures': [for (final t in failures) t.toUtc().toIso8601String()],
  };

  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;
}
