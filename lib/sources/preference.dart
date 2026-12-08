import '../epub/quality.dart';
import '../probe/probe_store.dart';
import 'sources.dart';

/// What decides the default source of one volume.
typedef VolumeOffer = ({bool hasIllustrations, bool blocked});

/// The source a volume is downloaded from unless the user picks another.
///
/// `wenku8-when-illustrated` takes wenku8 when it has the volume with an
/// illustration chapter (its scans are larger); otherwise bilinovel is
/// preferred. A blocked source (text withdrawn) is never chosen while
/// another one has the volume.
String preferredSource(
  String preference,
  Map<String, VolumeOffer> offers, {
  required String primary,
}) {
  final usable = {
    for (final e in offers.entries)
      if (!e.value.blocked) e.key: e.value,
  };
  if (usable.isEmpty) {
    return offers.containsKey(primary) ? primary : offers.keys.first;
  }
  if (preference == 'wenku8-when-illustrated' &&
      usable[wenku8]?.hasIllustrations == true) {
    return wenku8;
  }
  if (usable.containsKey(bilinovel)) return bilinovel;
  if (usable.containsKey(primary)) return primary;
  return usable.keys.first;
}

/// Short source names used in recommendation reasons.
const _shortNames = {bilinovel: '嗶哩', wenku8: '輕庫'};

String _short(String source) => _shortNames[source] ?? source;

/// What decides the recommended source of one aligned volume.
typedef QualityOffer = ({
  ProbeView? probe,
  bool hasIllustrations,
  bool blocked,
});

/// The recommended source of a volume and a short reason for the UI.
class Recommendation {
  final String source;
  final String reason;
  const Recommendation(this.source, this.reason);

  Map<String, Object?> toJson() => {'source': source, 'reason': reason};
}

/// Picks the source to download a volume from by its probed quality.
///
/// Blocked sources are excluded. Then, in order: the better edition
/// (台版 > 網譯 > web版 > unknown; an inferred edition loses to a confirmed
/// one of the same rank), illustrations over none, working illustrations
/// over dead ones, a probed volume over one whose probe failed. Remaining
/// ties follow [preferredSource].
Recommendation recommendSource(
  String preference,
  Map<String, QualityOffer> offers, {
  required String primary,
}) {
  String fallback(Map<String, QualityOffer> among) =>
      preferredSource(preference, {
        for (final e in among.entries)
          e.key: (
            hasIllustrations: e.value.hasIllustrations,
            blocked: e.value.blocked,
          ),
      }, primary: primary);

  final usable = {
    for (final e in offers.entries)
      if (!e.value.blocked) e.key: e.value,
  };
  if (usable.isEmpty) {
    return Recommendation(fallback(offers), '所有來源都已下架');
  }
  final scores = {for (final e in usable.entries) e.key: _Score(e.value)};
  final best = scores.values.reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
  final tied = {
    for (final e in usable.entries)
      if (scores[e.key]!.compareTo(best) == 0) e.key: e.value,
  };
  final chosen = tied.length == 1 ? tied.keys.single : fallback(tied);
  final mine = scores[chosen]!;

  final blocked = offers.keys.where((s) => !usable.containsKey(s)).toList();
  final rivals = scores.entries.where((e) => e.key != chosen).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final String why;
  if (rivals.isEmpty) {
    why = blocked.isEmpty
        ? '只有${_short(chosen)}有這一卷'
        : '${blocked.map(_short).join('、')}已下架';
  } else {
    why = mine.versus(rivals.first.key, rivals.first.value);
  }
  return Recommendation(chosen, '${mine.summary}；$why');
}

class _Score implements Comparable<_Score> {
  final Edition? edition;
  final bool inferred;
  final bool illustrationsKnown;
  final int? illustrations;
  final bool partial;
  final bool hasIllustrations;
  final bool dead;

  /// The probe of this volume failed, so nothing about it was confirmed.
  final bool failed;

  factory _Score(QualityOffer offer) {
    final p = offer.probe;
    final sampled = p?.sampled ?? false;
    final editions = sampled || (p?.inferred ?? false)
        ? p!.editions
        : const <Edition>[];
    final edition = editions.isEmpty
        ? null
        : editions.reduce((a, b) => _rank(a) >= _rank(b) ? a : b);
    final count = sampled ? p!.illustrations : null;
    return _Score._(
      edition,
      edition != null && !sampled,
      sampled,
      count,
      sampled && p!.illustrationsPartial,
      sampled ? (count ?? 0) > 0 || p!.imagesDead > 0 : offer.hasIllustrations,
      sampled && p!.imagesDead > 0,
      p?.error != null,
    );
  }

  _Score._(
    this.edition,
    this.inferred,
    this.illustrationsKnown,
    this.illustrations,
    this.partial,
    this.hasIllustrations,
    this.dead,
    this.failed,
  );

  static int _rank(Edition? e) => switch (e) {
    Edition.taiwan => 3,
    Edition.fan => 2,
    Edition.web => 1,
    null => 0,
  };

  int get _editionRank => _rank(edition);
  int get _confirmed => edition != null && !inferred ? 1 : 0;
  int get _pictures => !hasIllustrations ? 0 : (dead ? 1 : 2);

  @override
  int compareTo(_Score o) {
    for (final (a, b) in [
      (_editionRank, o._editionRank),
      (_confirmed, o._confirmed),
      (_pictures, o._pictures),
      (failed ? 0 : 1, o.failed ? 0 : 1),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    return 0;
  }

  String get _editionText => edition == null
      ? '版本不明'
      : inferred
      ? '推測${edition!.label}'
      : edition!.label;

  String get summary => [
    if (failed) '探查失敗',
    _editionText,
    if (!hasIllustrations)
      '沒有插圖'
    else if (dead)
      '插圖連結失效'
    else if (illustrationsKnown && illustrations != null)
      partial ? '插圖至少 $illustrations 張' : '插圖 $illustrations 張'
    else
      '有插圖',
  ].join('、');

  /// Why this beats [o] (of [source]), by the first criterion that differs.
  String versus(String source, _Score o) {
    final name = _short(source);
    if (_editionRank != o._editionRank) {
      return o.edition == null ? '$name版本不明' : '$name是${o._editionText}';
    }
    if (_confirmed != o._confirmed) return '$name的版本是推測';
    if (_pictures != o._pictures) {
      return o._pictures == 0 ? '$name沒有插圖' : '$name插圖連結失效';
    }
    if (failed != o.failed) return '$name探查失敗';
    return source == wenku8 ? '條件相同，嗶哩把插圖放在內文' : '條件相同，依來源偏好';
  }
}
