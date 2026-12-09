import 'dart:convert';

import 'package:lightnovel_epub_hub/library/folder_names.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _toTraditional = {'来': '來', '书': '書', '册': '冊'};
final _toSimplified = {for (final e in _toTraditional.entries) e.value: e.key};

Future<List<String>> Function(List<String>) _fake(Map<String, String> table) =>
    (inputs) async => [
      for (final s in inputs) s.split('').map((c) => table[c] ?? c).join(),
    ];

void main() {
  test(
    'libraryFileName converts into the script and keeps the extension',
    () async {
      expect(
        await libraryFileName(
          '来 上册.epub',
          Script.traditional,
          convert: _fake(_toTraditional),
        ),
        '來 上冊.epub',
      );
      expect(
        await libraryFileName(
          '來 上冊.epub',
          Script.simplified,
          convert: _fake(_toSimplified),
        ),
        '来 上册.epub',
      );
    },
  );

  test('libraryFolderName converts and makes the name safe', () async {
    expect(
      await libraryFolderName(
        '来自/书',
        Script.traditional,
        convert: _fake(_toTraditional),
      ),
      '來自_書',
    );
  });

  test('libraryPath puts each script under its own root', () async {
    expect(
      await libraryPath(
        '书',
        '书 上册.epub',
        Script.traditional,
        convert: _fake(_toTraditional),
      ),
      '繁體/書/書 上冊.epub',
    );
    expect(
      await libraryPath(
        '書',
        '書 上冊.epub',
        Script.simplified,
        convert: _fake(_toSimplified),
      ),
      '简体/书/书 上册.epub',
    );
  });

  test(
    'a 90 character CJK title stays within 255 bytes per component',
    () async {
      final title = '長' * 90;
      final path = await libraryPath(
        title,
        epubFileName(title, ['$title 第1卷']),
        Script.traditional,
        convert: _fake({}),
      );
      final parts = p.posix.split(path);
      expect(parts, hasLength(3));
      for (final part in parts) {
        expect(utf8.encode(part).length, lessThanOrEqualTo(255), reason: part);
      }
      expect(path, endsWith('.epub'));
    },
  );

  test('epubFileName follows upstream naming', () {
    expect(epubFileName('书', ['书 第1卷']), '书 第1卷.epub');
    expect(epubFileName('书', ['第1卷']), '书 第1卷.epub');
    expect(epubFileName('书', ['书']), '书.epub');
    expect(epubFileName('书', ['']), '书.epub');
    expect(epubFileName('书', ['第1卷', '第2卷']), '书.epub');
    expect(epubFileName('书/名', ['第1:卷']), '书_名 第1_卷.epub');
  });
}
