import 'dart:typed_data';

import 'package:image/image.dart' as img;

const _sigW = 16, _sigH = 24;

/// Mean per-channel difference (0..1) under which two images count as the
/// same picture. Measured on real books: a cover against its full-size scan
/// stays below 0.006, while different pages start around 0.02.
const _sameThreshold = 0.012;

/// Whether [candidate] is a larger rendering of the same picture as
/// [cover]: bigger, with the same aspect ratio and nearly the same pixels
/// once both are reduced to a small signature. Undecodable input is never a
/// match.
bool isLargerSameImage(List<int> cover, List<int> candidate) {
  final small = _decode(cover);
  final large = _decode(candidate);
  if (small == null || large == null) return false;
  if (large.width <= small.width || large.height <= small.height) return false;
  final ratio = (large.width / large.height) / (small.width / small.height);
  if ((ratio - 1).abs() > 0.04) return false;
  return _difference(_signature(small), _signature(large)) < _sameThreshold;
}

img.Image? _decode(List<int> bytes) {
  try {
    return img.decodeImage(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    );
  } on Object {
    return null;
  }
}

List<double> _signature(img.Image image) {
  final s = img.copyResize(
    image,
    width: _sigW,
    height: _sigH,
    interpolation: img.Interpolation.average,
  );
  return [
    for (var y = 0; y < _sigH; y++)
      for (var x = 0; x < _sigW; x++) ...[
        s.getPixel(x, y).rNormalized.toDouble(),
        s.getPixel(x, y).gNormalized.toDouble(),
        s.getPixel(x, y).bNormalized.toDouble(),
      ],
  ];
}

double _difference(List<double> a, List<double> b) {
  var sum = 0.0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}
