import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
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

  group('recommendSource', () {
    const pref = 'wenku8-when-illustrated';
    QualityOffer offer(
      ProbeView? probe, {
      bool hasIllustrations = true,
      bool blocked = false,
    }) => (probe: probe, hasIllustrations: hasIllustrations, blocked: blocked);
    ProbeView sampled(Edition? edition, {int? pictures, int dead = 0}) =>
        ProbeView(
          editions: [?edition],
          illustrations: pictures,
          imagesDead: dead,
          sampled: true,
        );

    test('illustrations decide between equal editions', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(sampled(Edition.taiwan)),
        'wenku8': offer(sampled(Edition.taiwan, pictures: 14)),
      }, primary: 'bilinovel');
      expect(r.source, 'wenku8');
      expect(r.reason, '台版、插圖 14 張；嗶哩沒有插圖');
      final partial = recommendSource(pref, {
        'bilinovel': offer(
          const ProbeView(
            editions: [Edition.taiwan],
            illustrations: 7,
            illustrationsPartial: true,
            sampled: true,
          ),
        ),
      }, primary: 'bilinovel');
      expect(partial.reason, '台版、插圖至少 7 張；只有嗶哩有這一卷');
    });

    test('the better edition beats illustrations', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(sampled(Edition.taiwan)),
        'wenku8': offer(sampled(Edition.fan, pictures: 9)),
      }, primary: 'wenku8');
      expect(r.source, 'bilinovel');
      expect(r.reason, '台版、沒有插圖；輕庫是網譯');
    });

    test('an inferred edition loses to a confirmed one of equal rank', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(sampled(Edition.fan, pictures: 2)),
        'wenku8': offer(
          const ProbeView(editions: [Edition.fan], inferred: true),
        ),
      }, primary: 'wenku8');
      expect(r.source, 'bilinovel');
      expect(r.reason, '網譯、插圖 2 張；輕庫的版本是推測');
      // An inferred 台版 still beats a confirmed 網譯.
      final up = recommendSource(pref, {
        'bilinovel': offer(sampled(Edition.fan, pictures: 2)),
        'wenku8': offer(
          const ProbeView(editions: [Edition.taiwan], inferred: true),
        ),
      }, primary: 'bilinovel');
      expect(up.source, 'wenku8');
      expect(up.reason, '推測台版、有插圖；嗶哩是網譯');
    });

    test('dead images count against a source', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(sampled(Edition.web, pictures: 5)),
        'wenku8': offer(sampled(Edition.web, pictures: 5, dead: 1)),
      }, primary: 'wenku8');
      expect(r.source, 'bilinovel');
      expect(r.reason, 'web版、插圖 5 張；輕庫插圖連結失效');
    });

    test('blocked sources are excluded', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(null, hasIllustrations: false),
        'wenku8': offer(sampled(Edition.taiwan, pictures: 3), blocked: true),
      }, primary: 'wenku8');
      expect(r.source, 'bilinovel');
      expect(r.reason, '版本不明、沒有插圖；輕庫已下架');
      expect(
        recommendSource(pref, {
          'wenku8': offer(null, blocked: true),
        }, primary: 'wenku8').reason,
        '所有來源都已下架',
      );
    });

    test('ties follow the source preference', () {
      final r = recommendSource(pref, {
        'bilinovel': offer(null),
        'wenku8': offer(null),
      }, primary: 'bilinovel');
      expect(r.source, 'wenku8');
      expect(r.reason, '版本不明、有插圖；條件相同，依來源偏好');
      expect(
        recommendSource(pref, {
          'bilinovel': offer(sampled(Edition.taiwan, pictures: 1)),
        }, primary: 'bilinovel').toJson(),
        {'source': 'bilinovel', 'reason': '台版、插圖 1 張；只有嗶哩有這一卷'},
      );
    });
  });
}
