import 'package:sqlite3/sqlite3.dart';

import '../engines/protocol.dart';
import '../epub/quality.dart';
import '../library/quality_backfill.dart';

/// Below this many characters a sampled text page is flagged as short
/// (truncated or withdrawn text).
const shortSampleChars = 300;

/// What is known about one volume of one source before downloading it.
class ProbeView {
  final List<Edition> editions;
  final List<String> groups;

  /// Illustrations found (probe: the illustration chapter's first page;
  /// download: packaged images), or null when the volume has none.
  final int? illustrations;

  /// [illustrations] counts only the first page of a longer chapter.
  final bool illustrationsPartial;
  final int imagesDead;
  final bool blocked;

  /// Editions copied from the other probed volumes of the source, which all
  /// agree; nothing else is known about this volume.
  final bool inferred;

  /// The credits name no edition; [editions] holds the one inferred from a
  /// fan translator's credit ([resolveEditions]).
  final bool editionInferred;

  /// Read from a downloaded file rather than probed.
  final bool fromDownload;

  /// The sampled text page was suspiciously short.
  final bool short;
  final String? error;

  /// Queued or running in the probe service.
  final bool pending;

  /// Measured on this volume (probe or download), so [illustrations] and
  /// [editions] describe it; false for inferred and not yet probed volumes.
  final bool sampled;

  const ProbeView({
    this.editions = const [],
    this.groups = const [],
    this.illustrations,
    this.illustrationsPartial = false,
    this.imagesDead = 0,
    this.blocked = false,
    this.inferred = false,
    this.editionInferred = false,
    this.fromDownload = false,
    this.short = false,
    this.error,
    this.pending = false,
    this.sampled = false,
  });

  ProbeView copyWith({bool? blocked, bool? pending}) => ProbeView(
    editions: editions,
    groups: groups,
    illustrations: illustrations,
    illustrationsPartial: illustrationsPartial,
    imagesDead: imagesDead,
    blocked: blocked ?? this.blocked,
    inferred: inferred,
    editionInferred: editionInferred,
    fromDownload: fromDownload,
    short: short,
    error: error,
    pending: pending ?? this.pending,
    sampled: sampled,
  );

  Map<String, Object?> toJson() => {
    'editions': [for (final e in editions) e.code],
    'groups': groups,
    'illustrations': illustrations,
    'illustrationsPartial': illustrationsPartial,
    'imagesDead': imagesDead,
    'blocked': blocked,
    'inferred': inferred,
    'editionInferred': editionInferred,
    'fromDownload': fromDownload,
    'short': short,
    'error': error,
    'pending': pending,
  };
}

/// Probe results in the `probes` table, keyed by (source, book, volume key).
class ProbeStore {
  final Database db;

  /// How long a successful probe stays valid for an unchanged volume.
  final Duration maxAge;

  /// How long a failed probe is kept before it is tried again.
  final Duration errorRetry;

  ProbeStore(
    this.db, {
    this.maxAge = const Duration(days: 30),
    this.errorRetry = const Duration(hours: 1),
  });

  void save(
    String source,
    int bookId,
    VolumeInfo volume,
    VolumeInspection result, {
    DateTime? at,
  }) {
    final credits = parseCredits(result.creditLines.join('\n'));
    final editions = resolveEditions(
      namedEditions(credits.editions, credits.bareEditions),
      fanCredit: credits.fanCredit,
      webNovel: isWebNovel(db, source, bookId),
    );
    db.execute('BEGIN');
    try {
      // A changed chapter list makes older rows of the volume meaningless.
      db.execute(
        'DELETE FROM probes WHERE source = ? AND book_id = ? '
        'AND volume_name = ?',
        [source, bookId, volume.name],
      );
      db.execute(
        'INSERT OR REPLACE INTO probes (source, book_id, volume_key, '
        'volume_name, editions, edition_inferred, credit_groups, '
        'illustrations, illustrations_partial, images_checked, images_dead, '
        'sample_chars, blocked, error, probed_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          source,
          bookId,
          volume.key,
          volume.name,
          editions.editions.map((e) => e.code).join(','),
          editions.inferred ? 1 : 0,
          encodeSources(credits.groups),
          result.illustrations,
          result.illustrationsPartial ? 1 : 0,
          result.imagesChecked,
          result.imagesDead,
          result.sampleChars,
          result.blocked ? 1 : 0,
          result.error,
          (at ?? DateTime.now()).toUtc().toIso8601String(),
        ],
      );
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Volumes of [volumes] that have an analysed single-volume download of
  /// their current chapter list; such a file tells more than a probe could.
  /// A download of an older chapter list (the volume grew or changed since)
  /// no longer describes the volume.
  Map<String, ProbeView> downloaded(
    String source,
    int bookId,
    List<VolumeInfo> volumes,
  ) {
    final current = {for (final v in volumes) v.name: v.key};
    final result = <String, ProbeView>{};
    for (final r in db.select(
      'SELECT volume_name, volume_key, editions, edition_inferred, sources, '
      'images, missing_images FROM downloads WHERE source = ? AND book_id = ? '
      'AND merged = 0 AND images IS NOT NULL '
      'ORDER BY created_at DESC, id DESC',
      [source, bookId],
    )) {
      final name = r['volume_name'] as String;
      if (current[name] != r['volume_key']) continue;
      final images = r['images'] as int;
      final missing = r['missing_images'] as int? ?? 0;
      result.putIfAbsent(
        name,
        () => ProbeView(
          editions: parseEditions(r['editions'] as String),
          editionInferred: r['edition_inferred'] == 1,
          groups: decodeSources(r['sources'] as String?),
          // Pictures that all failed to download are still pictures.
          illustrations: images > 0 || missing > 0 ? images : null,
          imagesDead: missing,
          fromDownload: true,
          sampled: true,
        ),
      );
    }
    return result;
  }

  /// The volumes of [volumes] that need probing, in the given order:
  /// neither downloaded nor probed recently with the current volume key.
  List<VolumeInfo> stale(
    String source,
    int bookId,
    List<VolumeInfo> volumes, {
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now()).toUtc();
    final done = downloaded(source, bookId, volumes).keys.toSet();
    final fresh = <String>{};
    for (final r in db.select(
      'SELECT volume_key, error, probed_at FROM probes '
      'WHERE source = ? AND book_id = ?',
      [source, bookId],
    )) {
      final probedAt = DateTime.tryParse(r['probed_at'] as String);
      if (probedAt == null) continue;
      final age = at.difference(probedAt);
      if (age < (r['error'] == null ? maxAge : errorRetry)) {
        fresh.add(r['volume_key'] as String);
      }
    }
    return [
      for (final v in volumes)
        if (!done.contains(v.name) && !fresh.contains(v.key)) v,
    ];
  }

  /// Everything known per volume name: downloads first, then probes of the
  /// current volume key, then an inferred edition for the rest. Volumes
  /// with nothing known and not [pending] are left out.
  Map<String, ProbeView> views(
    String source,
    int bookId,
    List<VolumeInfo> volumes, {
    bool bookBlocked = false,
    Set<String> pending = const {},
  }) {
    final fromDownloads = downloaded(source, bookId, volumes);
    final rows = {
      for (final r in db.select(
        'SELECT * FROM probes WHERE source = ? AND book_id = ?',
        [source, bookId],
      ))
        r['volume_key'] as String: r,
    };
    final known = <String, ProbeView>{};
    for (final v in volumes) {
      final view = fromDownloads[v.name] ?? _rowView(rows[v.key]);
      if (view != null) known[v.name] = view;
    }
    final inference = _infer(known.values.where((p) => p.error == null));
    final result = <String, ProbeView>{};
    for (final v in volumes) {
      var view = known[v.name];
      if ((view == null || view.error != null) && inference != null) {
        view = ProbeView(
          editions: inference.editions,
          groups: inference.groups,
          inferred: true,
          error: view?.error,
        );
      }
      final isPending = pending.contains(v.name);
      if (view == null && !isPending) continue;
      view ??= const ProbeView();
      result[v.name] = view.copyWith(
        blocked: bookBlocked || view.blocked,
        pending: isPending,
      );
    }
    return result;
  }

  static ProbeView? _rowView(Row? r) {
    if (r == null) return null;
    final sample = r['sample_chars'] as int?;
    final error = r['error'] as String?;
    return ProbeView(
      editions: parseEditions(r['editions'] as String),
      editionInferred: r['edition_inferred'] == 1,
      groups: decodeSources(r['credit_groups'] as String?),
      illustrations: r['illustrations'] as int?,
      illustrationsPartial: r['illustrations_partial'] == 1,
      imagesDead: r['images_dead'] as int,
      blocked: r['blocked'] == 1,
      short: sample != null && sample < shortSampleChars,
      error: error,
      sampled: error == null,
    );
  }

  /// The edition (and groups, when they agree too) shared by every known
  /// volume, or null when they differ or one has no credit.
  static ({List<Edition> editions, List<String> groups})? _infer(
    Iterable<ProbeView> known,
  ) {
    if (known.isEmpty) return null;
    String key(List<Object> items) =>
        (items.map((e) => '$e').toList()..sort()).join('\n');
    final editions = known.first.editions;
    if (editions.isEmpty) return null;
    if (known.any((p) => key(p.editions) != key(editions))) return null;
    final groups = known.first.groups;
    final sameGroups = known.every((p) => key(p.groups) == key(groups));
    return (editions: editions, groups: sameGroups ? groups : const []);
  }
}
