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
  final small = CoverImage.decode(cover);
  return small != null && small.isSmallerRenderingOf(candidate);
}

/// A decoded cover with its signature, computed once so that comparing it
/// with several candidates does not decode the cover again.
class CoverImage {
  final int _width, _height;
  final List<double> _signatureValues;

  CoverImage._(this._width, this._height, this._signatureValues);

  /// Null when [bytes] is not a decodable image.
  static CoverImage? decode(List<int> bytes) {
    final image = _decode(bytes);
    if (image == null) return null;
    return CoverImage._(image.width, image.height, _signature(image));
  }

  /// Whether [candidate] is a larger rendering of this picture (see
  /// [isLargerSameImage]).
  bool isSmallerRenderingOf(List<int> candidate) {
    final large = _decode(candidate);
    if (large == null) return false;
    if (large.width <= _width || large.height <= _height) return false;
    final ratio = (large.width / large.height) / (_width / _height);
    if ((ratio - 1).abs() > 0.04) return false;
    return _difference(_signatureValues, _signature(large)) < _sameThreshold;
  }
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
