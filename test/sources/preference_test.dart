import 'package:lightnovel_epub_hub/sources/preference.dart';
import 'package:test/test.dart';

void main() {
  const yes = (hasIllustrations: true, blocked: false);
  const plain = (hasIllustrations: false, blocked: false);
  const blocked = (hasIllustrations: true, blocked: true);

  test('wenku8 wins only with an illustration chapter', () {
    const pref = 'wenku8-when-illustrated';
    expect(
      preferredSource(pref, {
        'bilinovel': yes,
        'wenku8': yes,
      }, primary: 'bilinovel'),
      'wenku8',
    );
    expect(
      preferredSource(pref, {
        'bilinovel': yes,
        'wenku8': plain,
      }, primary: 'wenku8'),
      'bilinovel',
    );
  });

  test('blocked sources are skipped while another has the volume', () {
    const pref = 'wenku8-when-illustrated';
    expect(
      preferredSource(pref, {
        'bilinovel': plain,
        'wenku8': blocked,
      }, primary: 'wenku8'),
      'bilinovel',
    );
    expect(
      preferredSource(pref, {'wenku8': blocked}, primary: 'wenku8'),
      'wenku8',
    );
  });

  test('bilinovel preference ignores illustrations', () {
    expect(
      preferredSource('bilinovel', {
        'bilinovel': plain,
        'wenku8': yes,
      }, primary: 'wenku8'),
      'bilinovel',
    );
    expect(
      preferredSource('bilinovel', {'wenku8': yes}, primary: 'wenku8'),
      'wenku8',
    );
  });
}
