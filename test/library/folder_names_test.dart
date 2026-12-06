import 'package:bili_novel_server/library/folder_names.dart';
import 'package:test/test.dart';

const _table = {'来': '來', '书': '書', '册': '冊'};

Future<List<String>> _fake(List<String> inputs) async => [
  for (final s in inputs) s.split('').map((c) => _table[c] ?? c).join(),
];

void main() {
  group('libraryFileName', () {
    test('converts Traditional names and keeps Simplified ones', () async {
      expect(
        await libraryFileName('来 上册.epub', traditional: true, convert: _fake),
        '來 上冊.epub',
      );
      expect(
        await libraryFileName('来 上册.epub', traditional: false, convert: _fake),
        '来 上册.epub',
      );
    });

    test('marks the Simplified file when both names would collide', () async {
      expect(
        await libraryFileName('ABC 1.epub', traditional: true, convert: _fake),
        'ABC 1.epub',
      );
      expect(
        await libraryFileName('ABC 1.epub', traditional: false, convert: _fake),
        'ABC 1（簡）.epub',
      );
    });

    test('marks vertical files after the variant marker', () async {
      expect(
        await libraryFileName(
          'ABC 1.epub',
          traditional: false,
          vertical: true,
          convert: _fake,
        ),
        'ABC 1（簡）（直排）.epub',
      );
      expect(
        await libraryFileName(
          '来 上册.epub',
          traditional: true,
          vertical: true,
          convert: _fake,
        ),
        '來 上冊（直排）.epub',
      );
    });

    test('folder name is always Traditional', () async {
      expect(await libraryFolderName('来自/书', convert: _fake), '來自_書');
    });
  });
}
