import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../catalog/works.dart';
import '../db.dart';
import '../jobs/job_runner.dart';
import '../engines/protocol.dart';
import '../sources/preference.dart';
import '../sources/sources.dart';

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
      final fetched = <_Fetched>[];
      await Future.wait([
        for (final MapEntry(key: source, value: rows) in bySource.entries)
          () async {
            for (var i = 0; i < rows.length; i++) {
              if (i > 0) {
                await Future<void>.delayed(
                  runner.isBusy(source) ? busySpacing : spacing,
                );
              }
              final info = await _fetch(rows[i]);
              if (info != null) fetched.add((follow: rows[i], info: info));
              _done++;
            }
          }(),
      ]);
      await _reportAll(fetched);
      db.execute(
        "INSERT OR REPLACE INTO kv (key, value) VALUES ('follow.checked_at', ?)",
        [nowIso()],
      );
    } finally {
      _running = false;
    }
  }

  /// The followed book's site data, or null when it could not be read (the
  /// error is stored). A withdrawn book is reported here, and its data is
  /// still returned: its downloads count for the rest of the work.
  Future<NovelInfo?> _fetch(Row follow) async {
    final source = follow['source'] as String;
    final bookId = follow['book_id'] as int;
    NovelInfo info;
    try {
      info = await fetchNovel(source, bookId);
    } catch (e) {
      db.execute(
        'UPDATE follows SET update_summary = ?, check_error = ?, '
        'last_checked_at = ? WHERE source = ? AND book_id = ?',
        ['檢查失敗：$e', '$e', nowIso(), source, bookId],
      );
      return null;
    }
    if (info.blocked) {
      // Withdrawn text: nothing to download, so nothing to report as new.
      db.execute(
        "UPDATE follows SET has_update = 0, update_summary = '此來源已下架', "
        "new_volumes = '[]', changed_volumes = '[]', check_error = '', "
        'last_checked_at = ? WHERE source = ? AND book_id = ?',
        [nowIso(), source, bookId],
      );
    }
    return info;
  }

  /// Reports the fetched follows work by work, so the sources of one work
  /// are judged together.
  Future<void> _reportAll(List<_Fetched> fetched) async {
    String key(String source, int id) => '$source:$id';
    final byKey = {
      for (final f in fetched) key(f.follow['source'] as String, f.info.id): f,
    };
    final reported = <String>{};
    for (final f in fetched) {
      final source = f.follow['source'] as String;
      if (reported.contains(key(source, f.info.id))) continue;
      final work = <String, _Member>{};
      final ids = {
        source: f.info.id,
        for (final m in findMatches(db, source, f.info.id).values)
          m.book.source: m.book.id,
      };
      for (final MapEntry(key: s, value: id) in ids.entries) {
        final hit = byKey[key(s, id)];
        if (hit != null) {
          reported.add(key(s, id));
          work[s] = (follow: hit.follow, info: hit.info);
        } else if (_hasDownloads(s, id)) {
          // Not followed, but its downloads still count for the work.
          try {
            work[s] = (follow: null, info: await fetchNovel(s, id));
          } catch (_) {
            // Judged without it, as if nothing were downloaded there.
          }
        }
      }
      await _reportWork(work);
    }
  }

  bool _hasDownloads(String source, int bookId) => db.select(
    'SELECT 1 FROM downloads WHERE source = ? AND book_id = ? '
    'LIMIT 1',
    [source, bookId],
  ).isNotEmpty;

  /// Stores the new and changed volumes of each followed source of one work
  /// and starts its auto-downloads.
  ///
  /// The work's volumes are paired across sources as on the book page. A
  /// volume is new only when no source has it downloaded in the follow's
  /// script, and it is reported (and auto-downloaded) by one source only,
  /// the one [preferredSource] picks among the followed sources that have
  /// it. Changed volumes stay per source: they compare a source's own copy
  /// with its site.
  Future<void> _reportWork(Map<String, _Member> work) async {
    final primary = sources.keys.firstWhere(
      work.containsKey,
      orElse: () => work.keys.first,
    );
    final aligned = await alignVolumes(
      primary: primary,
      volumes: {
        for (final e in work.entries)
          e.key: [for (final v in e.value.info.volumes) v.name],
      },
      titles: {for (final e in work.entries) e.key: e.value.info.title},
      links: loadVolumeLinks(db, {
        for (final e in work.entries) e.key: e.value.info.id,
      }),
    );
    final states = {
      for (final e in work.entries)
        e.key: volumeStates(db, e.key, e.value.info.id, e.value.info.volumes),
    };
    final reporting = {
      for (final e in work.entries)
        if (e.value.follow != null && !e.value.info.blocked) e.key: e.value,
    };
    final added = {for (final s in reporting.keys) s: <String>{}};
    final changed = {for (final s in reporting.keys) s: <String>{}};
    for (final row in aligned) {
      final offers = {
        for (final MapEntry(key: s, value: name) in row.names.entries)
          if (reporting.containsKey(s))
            s: (
              hasIllustrations: reporting[s]!.info.volumes
                  .firstWhere((v) => v.name == name)
                  .hasIllustrations,
              blocked: false,
            ),
      };
      if (offers.isEmpty) continue;
      final owner = preferredSource(offers, primary: primary);
      for (final s in offers.keys) {
        final name = row.names[s]!;
        final state = states[s]![name]!;
        final tw = reporting[s]!.follow!['traditional'] == 1;
        bool downloaded(String source) {
          final other = states[source]![row.names[source]!]!;
          return tw ? other.tw : other.original;
        }

        if (state.updated) {
          changed[s]!.add(name);
        } else if (s == owner && !row.names.keys.any(downloaded)) {
          added[s]!.add(name);
        }
      }
    }
    for (final MapEntry(key: source, value: member) in reporting.entries) {
      // In the source's own volume order.
      List<String> inOrder(Set<String> names) => [
        for (final v in member.info.volumes)
          if (names.contains(v.name)) v.name,
      ];
      _store(member, inOrder(added[source]!), inOrder(changed[source]!));
    }
  }

  void _store(_Member member, List<String> added, List<String> changed) {
    final follow = member.follow!;
    final source = follow['source'] as String;
    final bookId = follow['book_id'] as int;
    final info = member.info;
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
          traditional: follow['traditional'] == 1,
          origin: 'follow',
        ),
      );
    }
  }
}

/// A followed book with its site data.
typedef _Fetched = ({Row follow, NovelInfo info});

/// One source of a work being checked; [follow] is null for a source that
/// is not followed but has downloads.
typedef _Member = ({Row? follow, NovelInfo info});
