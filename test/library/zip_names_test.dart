import 'dart:convert';

import 'package:lightnovel_epub_hub/library/zip_names.dart';
import 'package:test/test.dart';

int bytes(String s) => utf8.encode(s).length;

void main() {
  test('short paths are kept as they are', () {
    final names = zipEntryNames(['人類衰退之後/人類衰退之後 1.epub', '書/書.epub']);
    expect(names, {
      '人類衰退之後/人類衰退之後 1.epub': '人類衰退之後/人類衰退之後 1.epub',
      '書/書.epub': '書/書.epub',
    });
  });

  test('a long folder is shortened once for all of its files', () {
    const title = '一覺醒來坐擁神裝和飛船，我決定以買一套獨門獨戶的房子為目標作為傭兵自由地活下去';
    final paths = [
      '$title/$title 1 特里梅因衝突.epub',
      '$title/$title 5 伊茲路克斯星系的結晶戰役.epub',
    ];
    final names = zipEntryNames(paths);
    for (final path in paths) {
      expect(bytes(names[path]!), lessThanOrEqualTo(maxZipEntryBytes));
      expect(names[path], endsWith(path.split('/').last));
    }
    final folders = names.values.map((n) => n.split('/').first).toSet();
    expect(folders, hasLength(1));
    expect(title, startsWith(folders.single));
    expect(folders.single, isNotEmpty);
  });

  test('a file too long for any folder goes to the top level', () {
    final file = '${'長' * 90}.epub';
    final names = zipEntryNames(['書/$file'], maxBytes: 200);
    final name = names['書/$file']!;
    expect(name, isNot(contains('/')));
    expect(name, endsWith('.epub'));
    expect(bytes(name), lessThanOrEqualTo(200));
  });

  test('names stay unique after shortening', () {
    final a = '${'長' * 90}甲.epub';
    final b = '${'長' * 90}乙.epub';
    final names = zipEntryNames(['書/$a', '書/$b'], maxBytes: 200);
    expect(names.values.toSet(), hasLength(2));
    for (final n in names.values) {
      expect(bytes(n), lessThanOrEqualTo(200));
    }
  });
}
