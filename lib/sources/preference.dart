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
