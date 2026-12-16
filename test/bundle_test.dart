import 'package:lightnovel_epub_hub/bundle.dart';
import 'package:test/test.dart';

void main() {
  // The test runner's executable has no job.exe beside it on any platform.
  test('outside the Windows folder nothing resolves against it', () {
    expect(windowsBundleRoot, isNull);
    expect(inBundle('data'), isNull);
  });
}
