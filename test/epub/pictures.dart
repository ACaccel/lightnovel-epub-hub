import 'package:image/image.dart' as img;

/// A JPEG of a smooth synthetic scene; the same [scene] at different sizes
/// is the same picture, like a site thumbnail and the scan it came from.
List<int> picture(int width, int height, {int scene = 0}) {
  final image = img.Image(width: width, height: height);
  for (var py = 0; py < height; py++) {
    for (var px = 0; px < width; px++) {
      final x = px / width, y = py / height;
      final r = scene == 0 ? x : 1 - y;
      final g = scene == 0 ? y : x * y;
      final b = scene == 0 ? (x + y) / 2 : 1 - x;
      image.setPixelRgb(px, py, r * 255, g * 255, b * 255);
    }
  }
  return img.encodeJpg(image, quality: 90);
}
