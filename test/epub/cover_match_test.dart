import 'package:lightnovel_epub_hub/epub/cover_match.dart';
import 'package:test/test.dart';

import 'pictures.dart';

bool isLargerSameImage(List<int> cover, List<int> candidate) =>
    CoverImage.decode(cover)?.isSmallerRenderingOf(candidate) ?? false;

void main() {
  final thumb = picture(200, 300);

  test('a larger copy of the same picture matches', () {
    expect(isLargerSameImage(thumb, picture(600, 900)), isTrue);
  });

  test('a different picture does not match', () {
    expect(isLargerSameImage(thumb, picture(600, 900, scene: 1)), isFalse);
  });

  test('a copy that is not larger does not match', () {
    expect(isLargerSameImage(thumb, picture(200, 300)), isFalse);
    expect(isLargerSameImage(picture(600, 900), thumb), isFalse);
  });

  test('a different aspect ratio does not match', () {
    expect(isLargerSameImage(thumb, picture(800, 900)), isFalse);
  });

  test('undecodable bytes do not match', () {
    expect(isLargerSameImage(thumb, [0xFF, 0xD8, 0xFF, 0xE0, 1, 2]), isFalse);
    expect(isLargerSameImage([1, 2, 3], picture(600, 900)), isFalse);
  });
}
