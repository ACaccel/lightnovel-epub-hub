import 'dart:convert';

final RegExp _unsafeChars = RegExp(r'[/\\:*?"<>|\x00-\x1F\x7F]');

/// Longest name [safeFileName] returns, in UTF-8 bytes. File systems allow
/// 255 bytes per name and CJK takes 3 bytes per character, so a limit in
/// characters is not enough. The margin leaves room for the edition label or
/// counter that library placement may insert later.
const int maxSafeNameBytes = 200;

// Device names Windows refuses as a file name, with or without an extension.
final RegExp _reservedName = RegExp(
  r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$',
  caseSensitive: false,
);

// A short alphanumeric extension such as `.epub`, kept when the name is cut.
final RegExp _extension = RegExp(r'\.[A-Za-z0-9]{1,5}$');

const String _emptyName = 'untitled';

/// Makes [name] usable as a file name on common file systems.
///
/// Replaces reserved and control characters with `_`, trims leading/trailing
/// dots and spaces, prefixes Windows device names with `_`, and limits the
/// length to [maxSafeNameBytes] of UTF-8 on code point boundaries, so
/// surrogate pairs are never split and a trailing extension survives. A name
/// that would be empty becomes [fallback] (`untitled` by default), so joining
/// it into a path never drops a level.
String safeFileName(String name, {String fallback = _emptyName}) {
  var result = _trim(name.replaceAll(_unsafeChars, '_'));
  if (result.isEmpty) return fallback;
  // Before the cut, so the added character counts towards the limit.
  if (_reservedName.hasMatch(result.split('.').first.trimRight())) {
    result = '_$result';
  }
  if (utf8.encode(result).length > maxSafeNameBytes) {
    final ext = _extension.firstMatch(result)?.group(0) ?? '';
    final base = truncateUtf8(
      result.substring(0, result.length - ext.length),
      maxSafeNameBytes - utf8.encode(ext).length,
    );
    result = _trim(base) + ext;
  }
  return result.isEmpty ? fallback : result;
}

/// The longest start of [s] that fits in [maxBytes] of UTF-8, cut on a code
/// point boundary so a surrogate pair is never split; empty when not even
/// one character fits. Callers trim what the cut leaves at the end.
String truncateUtf8(String s, int maxBytes) {
  var bytes = 0;
  final out = StringBuffer();
  for (final rune in s.runes) {
    bytes += utf8.encode(String.fromCharCode(rune)).length;
    if (bytes > maxBytes) break;
    out.writeCharCode(rune);
  }
  return out.toString();
}

String _trim(String s) => s.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
