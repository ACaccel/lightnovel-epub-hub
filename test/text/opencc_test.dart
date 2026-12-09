import 'package:lightnovel_epub_hub/text/opencc.dart';
import 'package:test/test.dart';

void main() {
  test(
    's2tw uses Taiwan glyphs and context-aware characters without phrase changes',
    () async {
      final out = await openccConvert(['头发发现软件里面为了线'], 's2tw');
      expect(out, ['頭髮發現軟件裡面為了線']);
    },
  );

  test('round-trips newlines, quotes and empty strings', () async {
    final inputs = ['第一行\n第二行', '"引号" \\ 反斜线', '', 'abc'];
    final out = await openccConvert(inputs, 's2tw');
    expect(out, ['第一行\n第二行', '"引號" \\ 反斜線', '', 'abc']);
  });

  test('empty input does not start a process', () async {
    expect(await openccConvert([], 't2s'), isEmpty);
  });

  test(
    'a conversion that outlives its time limit is killed and reported',
    () async {
      await expectLater(
        openccConvert(['书'], 's2tw', timeout: Duration.zero),
        throwsA(isA<OpenccException>()),
      );
    },
  );

  test('an unknown configuration is an OpenccException', () async {
    await expectLater(
      openccConvert(['书'], 'no-such-config'),
      throwsA(isA<OpenccException>()),
    );
    expect(OpenccException('x').toString(), 'OpenccException: x');
  });

  test('t2s and jp2t convert in the other direction', () async {
    expect(await openccConvert(['頭髮'], 't2s'), ['头发']);
    expect(await openccConvert(['読'], 'jp2t'), ['讀']);
  });
}
