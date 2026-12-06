import 'dart:convert';

import 'package:path/path.dart' as p;

/// Windows Explorer rejects a whole ZIP once any entry name exceeds 260
/// bytes; the margin covers tools that count differently.
const int maxZipEntryBytes = 240;

/// Maps library paths (`folder/file.epub`) to ZIP entry names that fit in
/// [maxBytes] of UTF-8. File names stay intact; a book's folder is shortened
/// just enough for its longest file, so all of its files share one folder.
/// A file name too long for any folder is placed at the top level, shortened
/// before its extension. Names stay unique.
Map<String, String> zipEntryNames(
  Iterable<String> paths, {
  int maxBytes = maxZipEntryBytes,
}) {
  final byFolder = <String, List<String>>{};
  for (final path in paths) {
    byFolder.putIfAbsent(p.posix.dirname(path), () => []).add(path);
  }
  final used = <String>{};
  final names = <String, String>{};
  for (final MapEntry(key: folder, value: files) in byFolder.entries) {
    final longest = files
        .map((f) => _bytes(p.posix.basename(f)))
        .reduce((a, b) => a > b ? a : b);
    final room = maxBytes - longest - 1;
    final dir = folder == '.' ? '' : _shorten(folder, room);
    for (final file in files) {
      final base = p.posix.basename(file);
      final name = dir.isEmpty
          ? _shortenKeepingExtension(base, maxBytes)
          : '$dir/$base';
      names[file] = _unique(name, used, maxBytes);
    }
  }
  return names;
}

int _bytes(String s) => utf8.encode(s).length;

/// Cuts [s] at a code point boundary so it fits in [max] bytes; returns ''
/// when not even one character fits.
String _shorten(String s, int max) {
  if (max <= 0) return '';
  if (_bytes(s) <= max) return s;
  final out = StringBuffer();
  var used = 0;
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    final size = _bytes(ch);
    if (used + size > max) break;
    out.write(ch);
    used += size;
  }
  return out.toString().replaceAll(RegExp(r'[. ]+$'), '');
}

String _shortenKeepingExtension(String name, int max) {
  final ext = p.posix.extension(name);
  final stem = name.substring(0, name.length - ext.length);
  return '${_shorten(stem, max - _bytes(ext))}$ext';
}

String _unique(String name, Set<String> used, int max) {
  var candidate = name;
  for (var n = 2; !used.add(candidate); n++) {
    final ext = p.posix.extension(name);
    final suffix = ' ($n)$ext';
    final stem = name.substring(0, name.length - ext.length);
    candidate = '${_shorten(stem, max - _bytes(suffix))}$suffix';
  }
  return candidate;
}
