import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../jobs/job_runner.dart';
import '../engines/protocol.dart';

/// Download state of one volume, derived from the downloads table.
class VolumeState {
  final bool original;
  final bool tw;

  /// A downloaded copy exists but its chapter list differs from the site.
  final bool updated;

  const VolumeState(this.original, this.tw, this.updated);
}

Map<String, VolumeState> volumeStates(
  Database db,
  String source,
  int bookId,
  List<VolumeInfo> volumes,
) {
  final rows = db.select(
    'SELECT volume_name, volume_key, variant FROM downloads '
    'WHERE source = ? AND book_id = ?',
    [source, bookId],
  );
  return {
    for (final v in volumes)
      v.name: () {
        final mine = rows.where((r) => r['volume_name'] == v.name).toList();
        bool has(String variant) => mine.any((r) => r['variant'] == variant);
        return VolumeState(
          has('original'),
          has('tw'),
          mine.isNotEmpty && mine.every((r) => r['volume_key'] != v.key),
        );
      }(),
  };
}

/// Daily check of followed books for new or changed volumes.
class FollowChecker {
  final Database db;
  final Future<NovelInfo> Function(String source, int bookId) fetchNovel;
  final JobRunner runner;

  /// Pause between two books of one source. Sources are checked side by
  /// side, since each site limits its own request rate.
  final Duration spacing;

  /// Pause while a download of that source shares its request budget.
  final Duration busySpacing;

  /// Told about volumes that are not downloaded yet (e.g. to probe them).
  final void Function(String source, NovelInfo info, List<String> volumes)?
  onNotDownloaded;
  bool _running = false;
  int _done = 0;
  int _total = 0;

  FollowChecker(
    this.db, {
    required this.fetchNovel,
    required this.runner,
    this.spacing = const Duration(seconds: 5),
    this.busySpacing = const Duration(seconds: 20),
    this.onNotDownloaded,
  });

  bool get isRunning => _running;

  /// Books checked and to check in the current pass.
  ({int done, int total}) get progress => (done: _done, total: _total);

  /// Checks when the last full pass is older than [maxAge].
  Future<void> checkIfDue({Duration maxAge = const Duration(hours: 24)}) async {
    final last = db.select(
      "SELECT value FROM kv WHERE key = 'follow.checked_at'",
    );
    if (last.isNotEmpty) {
      final at = DateTime.tryParse(last.first['value'] as String);
      if (at != null && DateTime.now().toUtc().difference(at) < maxAge) return;
    }
    await checkAll();
  }

  Future<void> checkAll() async {
    if (_running) return;
    _running = true;
    try {
      final bySource = <String, List<Row>>{};
      for (final r in db.select(
        'SELECT * FROM follows ORDER BY source, book_id',
      )) {
        bySource.putIfAbsent(r['source'] as String, () => []).add(r);
      }
      _done = 0;
      _total = bySource.values.fold(0, (n, rows) => n + rows.length);
      await Future.wait([
        for (final MapEntry(key: source, value: rows) in bySource.entries)
          () async {
            for (var i = 0; i < rows.length; i++) {
              if (i > 0) {
                await Future<void>.delayed(
                  runner.isBusy(source) ? busySpacing : spacing,
                );
              }
              await _checkOne(rows[i]);
              _done++;
            }
          }(),
      ]);
      db.execute(
        "INSERT OR REPLACE INTO kv (key, value) VALUES ('follow.checked_at', ?)",
        [nowIso()],
      );
    } finally {
      _running = false;
    }
  }

  Future<void> _checkOne(Row follow) async {
    final source = follow['source'] as String;
    final bookId = follow['book_id'] as int;
    final traditional = follow['traditional'] == 1;
    NovelInfo info;
    try {
      info = await fetchNovel(source, bookId);
    } catch (e) {
      db.execute(
        'UPDATE follows SET update_summary = ?, check_error = ?, '
        'last_checked_at = ? WHERE source = ? AND book_id = ?',
        ['檢查失敗：$e', '$e', nowIso(), source, bookId],
      );
      return;
    }
    if (info.blocked) {
      // Withdrawn text: nothing to download, so nothing to report as new.
      db.execute(
        "UPDATE follows SET has_update = 0, update_summary = '此來源已下架', "
        "new_volumes = '[]', changed_volumes = '[]', check_error = '', "
        'last_checked_at = ? WHERE source = ? AND book_id = ?',
        [nowIso(), source, bookId],
      );
      return;
    }
    final states = volumeStates(db, source, bookId, info.volumes);
    final variantKey = traditional ? 'tw' : 'original';
    final added = <String>[];
    final changed = <String>[];
    for (final v in info.volumes) {
      final s = states[v.name]!;
      final hasVariant = variantKey == 'tw' ? s.tw : s.original;
      if (s.updated) {
        changed.add(v.name);
      } else if (!hasVariant) {
        added.add(v.name);
      }
    }
    if (added.isNotEmpty) onNotDownloaded?.call(source, info, added);
    final hasUpdate = added.isNotEmpty || changed.isNotEmpty;
    final summary = [
      if (added.isNotEmpty) '未下載 ${added.length} 卷：${added.join('、')}',
      if (changed.isNotEmpty) '內容有更新：${changed.join('、')}',
    ].join('；');
    db.execute(
      'UPDATE follows SET has_update = ?, update_summary = ?, '
      "new_volumes = ?, changed_volumes = ?, check_error = '', "
      'last_checked_at = ? WHERE source = ? AND book_id = ?',
      [
        hasUpdate ? 1 : 0,
        summary,
        jsonEncode(added),
        jsonEncode(changed),
        nowIso(),
        source,
        bookId,
      ],
    );
    if (hasUpdate &&
        follow['auto_download'] == 1 &&
        !runner.hasPendingForBook(source, bookId)) {
      runner.enqueue(
        NewJob(
          source: source,
          bookId: bookId,
          // Keeps the library folder chosen when the book was followed.
          bookTitle: follow['book_title'] as String,
          volumes: [...added, ...changed],
          merge: false,
          traditional: traditional,
          origin: 'follow',
        ),
      );
    }
  }
}
