import 'dart:convert';
import 'dart:math';

import 'package:lightnovel_epub_hub/epub/file_name.dart';
import 'package:lightnovel_epub_hub/library/placement.dart';
import 'package:lightnovel_epub_hub/library/zip_names.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _seeds = 2000;

const _pieces = [
  'a', 'Z', '9', ' ', '.', '..', '-', '_', '(2)', 'con', 'NUL', 'com1',
  '書', '轻', '小說', '［台版］', '・', '！', //
  '🚀', '𠮷', '👨‍👩‍👧', 'e\u0301', 'か\u3099', '\u200B',
  '/', '\\', ':', '*', '?', '"', '<', '>', '|', '\u0000', '\n', '\u007F',
  '.epub', '.tar.gz',
];

final _unsafe = RegExp(r'[/\\:*?"<>|\x00-\x1F\x7F]');
final _device = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
  caseSensitive: false,
);

int _bytes(String s) => utf8.encode(s).length;

/// A surrogate without its pair does not survive a round trip.
bool _validText(String s) => utf8.decode(utf8.encode(s)) == s;

/// Mostly short names, some around and far beyond the byte limits.
String _name(Random random) {
  final length = switch (random.nextInt(5)) {
    0 => random.nextInt(3),
    1 => 40 + random.nextInt(120),
    _ => 1 + random.nextInt(15),
  };
  final out = StringBuffer();
  // A run of one piece reaches the limits more exactly than a mix.
  final run = random.nextInt(4) == 0
      ? _pieces[random.nextInt(_pieces.length)]
      : null;
  for (var i = 0; i < length; i++) {
    out.write(
      run != null && random.nextInt(10) != 0
          ? run
          : _pieces[random.nextInt(_pieces.length)],
    );
  }
  return out.toString();
}

/// What is wrong with [result] as made by [safeFileName] from [name].
List<String> _safeProblems(String name, String result) => [
  if (result.isEmpty) 'empty',
  if (!_validText(result)) 'broken surrogate pair',
  if (_unsafe.hasMatch(result)) 'unsafe character',
  if (RegExp(r'^[. ]|[. ]$').hasMatch(result)) 'dot or space at an end',
  if (_device.hasMatch(result.split('.').first.trimRight())) 'device name',
  if (name.endsWith('.epub') &&
      name.replaceAll(RegExp(r'[. ]'), '') != 'epub' &&
      !result.endsWith('.epub'))
    'extension lost',
];

void main() {
  test('safeFileName gives a usable name ($_seeds names)', () {
    for (var seed = 0; seed < _seeds; seed++) {
      final random = Random(seed);
      final name = _name(random) + (random.nextBool() ? '.epub' : '');
      final result = safeFileName(name);
      final reason = 'seed $seed: ${jsonEncode(name)}';
      expect(_safeProblems(name, result), isEmpty, reason: reason);
      // A device name gets its `_` after the cut; see the next test.
      if (!result.startsWith('_')) {
        expect(
          _bytes(result),
          lessThanOrEqualTo(maxSafeNameBytes),
          reason: reason,
        );
      }
    }
  });

  test('safeFileName keeps a long device name within the limit', () {
    final name = 'con.${'a' * 300}.epub';
    final result = safeFileName(name);
    expect(_safeProblems(name, result), isEmpty);
    expect(_bytes(result), lessThanOrEqualTo(maxSafeNameBytes));
  });

  test('truncateUtf8 gives the longest start that fits ($_seeds names)', () {
    for (var seed = 0; seed < _seeds; seed++) {
      final random = Random(seed);
      final name = _name(random);
      final max = random.nextInt(80);
      final result = truncateUtf8(name, max);
      final reason = 'seed $seed: ${jsonEncode(name)} to $max';
      expect(name, startsWith(result), reason: reason);
      expect(_validText(result), isTrue, reason: reason);
      expect(_bytes(result), lessThanOrEqualTo(max), reason: reason);
      if (result != name) {
        final next = String.fromCharCode(
          name.substring(result.length).runes.first,
        );
        expect(_bytes(result + next), greaterThan(max), reason: reason);
      }
    }
  });

  test('fileNameWithSuffix fits and keeps suffix and extension '
      '($_seeds names)', () {
    const suffixes = ['(1)', '［台版・輕小說文庫］', '［版本不明・嗶哩輕小說］(12)'];
    for (var seed = 0; seed < _seeds; seed++) {
      final random = Random(seed);
      final name = '${safeFileName(_name(random))}.epub';
      final suffix = suffixes[random.nextInt(suffixes.length)];
      final end = '$suffix.epub';
      final max = random.nextBool()
          ? maxFileNameBytes
          : _bytes(end) + random.nextInt(60);
      final result = fileNameWithSuffix(name, suffix, maxBytes: max);
      final reason = 'seed $seed: ${jsonEncode(name)} $suffix to $max';
      expect(result, endsWith(end), reason: reason);
      expect(_validText(result), isTrue, reason: reason);
      expect(_bytes(result), lessThanOrEqualTo(max), reason: reason);
      final base = result.substring(0, result.length - end.length);
      expect(name, startsWith(base), reason: reason);
      if (_bytes('$name$suffix') <= max) {
        expect('$base.epub', name, reason: reason);
      }
    }
  });

  test('zipEntryNames gives unique names that fit ($_seeds sets)', () {
    for (var seed = 0; seed < _seeds; seed++) {
      final random = Random(seed);
      final max = random.nextInt(4) == 0
          ? 30 + random.nextInt(80)
          : maxZipEntryBytes;
      // Folders sharing a long start collide once shortened.
      final start = safeFileName(_name(random));
      String folder() => [
        if (random.nextBool()) '繁體',
        random.nextInt(3) == 0
            ? safeFileName('$start${random.nextInt(9)}')
            : safeFileName(_name(random)),
      ].join('/');
      final folders = [
        '.',
        for (var i = 1 + random.nextInt(4); i > 0; i--) folder(),
      ];
      final bases = [
        for (var i = 1 + random.nextInt(3); i > 0; i--)
          fileNameWithSuffix('${safeFileName(_name(random))}.epub', ''),
      ];
      final paths = {
        for (var i = 1 + random.nextInt(8); i > 0; i--)
          p.posix.normalize(
            p.posix.join(
              folders[random.nextInt(folders.length)],
              bases[random.nextInt(bases.length)],
            ),
          ),
      };
      final names = zipEntryNames(paths, maxBytes: max);
      final reason = 'seed $seed, max $max: ${jsonEncode(paths.toList())}';
      expect(names.keys.toSet(), paths, reason: reason);
      expect(names.values.toSet(), hasLength(paths.length), reason: reason);
      final folderOf = <String, String>{};
      for (final MapEntry(key: path, value: name) in names.entries) {
        final why = '$reason\n${jsonEncode(path)} -> ${jsonEncode(name)}';
        expect(_validText(name), isTrue, reason: why);
        expect(_bytes(name), lessThanOrEqualTo(max), reason: why);
        expect(name.split('/'), everyElement(isNotEmpty), reason: why);
        expect(name, endsWith('.epub'), reason: why);

        final folder = p.posix.dirname(name);
        final base = p.posix.basename(name);
        final original = p.posix.basename(path);
        // A name made unique may be cut to make room for its number.
        final numbered = RegExp(r' \(\d+\)\.epub$').hasMatch(base);
        if (folder != '.' && !numbered) {
          expect(base, original, reason: why);
        }
        if (!numbered) {
          final first = folderOf.putIfAbsent(
            p.posix.dirname(path),
            () => folder,
          );
          expect(folder, first, reason: why);
        }
      }
    }
  });
}
