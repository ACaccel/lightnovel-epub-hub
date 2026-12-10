import '../epub/quality.dart';
import '../probe/probe_store.dart';
import 'sources.dart';

/// What decides the default source of one volume.
typedef VolumeOffer = ({bool hasIllustrations, bool blocked});

/// The source a volume is downloaded from when probes do not tell sources
/// apart: bilinovel, which puts illustrations back at their place in the
/// text, while wenku8 keeps them all in the volume's illustration chapter.
/// A blocked source (text withdrawn) is never chosen while another one has
/// the volume.
String preferredSource(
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
/// (台版 > 網譯 > web版 > unknown; an edition copied from other volumes or
/// inferred from a translator's credit loses to a confirmed one of the same
/// rank), illustrations over none, working illustrations
/// over dead ones, a probed volume over one whose probe failed. Remaining
/// ties follow [preferredSource].
Recommendation recommendSource(
  Map<String, QualityOffer> offers, {
  required String primary,
}) {
  String fallback(Map<String, QualityOffer> among) => preferredSource({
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

  /// Why [edition] is not confirmed: 推測 (copied from the source's other
  /// volumes) or 推定 (inferred from a translator's credit); null when it is.
  final String? guess;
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
      edition == null
          ? null
          : !sampled
          ? '推測'
          : p!.editionInferred
          ? '推定'
          : null,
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
    this.guess,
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
  int get _confirmed => edition != null && guess == null ? 1 : 0;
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

  String get _editionText =>
      edition == null ? '版本不明' : '${guess ?? ''}${edition!.label}';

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
    if (_confirmed != o._confirmed) return '$name的版本是${o.guess}';
    if (_pictures != o._pictures) {
      return o._pictures == 0 ? '$name沒有插圖' : '$name插圖連結失效';
    }
    if (failed != o.failed) return '$name探查失敗';
    return source == wenku8 ? '條件相同，嗶哩把插圖放在內文' : '條件相同，依來源偏好';
  }
}
