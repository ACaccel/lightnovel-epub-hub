import 'package:lightnovel_epub_hub/epub/href.dart';
import 'package:test/test.dart';

void main() {
  test('decodeHref decodes escapes and survives malformed ones', () {
    expect(decodeHref('images/%E5%9C%96.jpg'), 'images/圖.jpg');
    expect(decodeHref('images/100%.jpg'), 'images/100%.jpg');
    expect(decodeHref('a/%ZZ.jpg'), 'a/%ZZ.jpg');
    expect(decodeHref('a/%FF.jpg'), 'a/%FF.jpg');
  });
}
