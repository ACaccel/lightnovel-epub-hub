import 'package:lightnovel_epub_hub/text/display_text.dart';
import 'package:test/test.dart';

void main() {
  test('converts in one batch and caches results', () async {
    final calls = <List<String>>[];
    final display = DisplayText(
      convert: (inputs) async {
        calls.add(inputs);
        return [for (final s in inputs) '[$s]'];
      },
    );

    final tw = await display.lookup(['学园', '连载', '学园', null, '']);
    expect(tw('学园'), '[学园]');
    expect(tw('连载'), '[连载]');
    expect(tw('other'), 'other');
    expect(calls, [
      ['学园', '连载'],
    ]);

    final again = await display.lookup(['学园', '奇幻']);
    expect(again('学园'), '[学园]');
    expect(calls.last, ['奇幻']);
  });

  test('falls back to the original text when conversion fails', () async {
    final display = DisplayText(convert: (_) async => throw Exception('x'));
    final tw = await display.lookup(['学园']);
    expect(tw('学园'), '学园');
  });

  test('clears the cache when it grows past the limit', () async {
    var count = 0;
    final display = DisplayText(
      maxEntries: 2,
      convert: (inputs) async {
        count += inputs.length;
        return inputs;
      },
    );
    await display.lookup(['a', 'b']);
    await display.lookup(['c']);
    await display.lookup(['a']);
    expect(count, 4);
  });
}
