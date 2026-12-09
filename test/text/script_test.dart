import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:test/test.dart';

void main() {
  test('each script has its own root, OpenCC config and variant', () {
    expect(Script.traditional.root, '繁體');
    expect(Script.simplified.root, '简体');
    expect(Script.traditional.opencc, 's2tw');
    expect(Script.simplified.opencc, 'tw2s');
    expect(Script.traditional.variant, 'tw');
    expect(Script.simplified.variant, 'original');
  });

  test('of and fromVariant are inverses', () {
    expect(Script.of(traditional: true), Script.traditional);
    expect(Script.of(traditional: false), Script.simplified);
    for (final s in Script.values) {
      expect(Script.fromVariant(s.variant), s);
    }
    expect(Script.fromVariant('tw2s'), isNull);
    expect(Script.fromVariant(''), isNull);
  });

  test('convert goes through OpenCC into the script', () async {
    expect(await Script.traditional.convert(['软件', '']), ['軟件', '']);
    expect(await Script.simplified.convert(['軟體']), ['软体']);
    expect(await Script.simplified.convert([]), isEmpty);
  });
}
