import '../text/opencc.dart';

final _stripped = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// Normalizes strings for matching: Traditional to Simplified, lowercase,
/// and everything except letters and digits (whitespace, punctuation of any
/// width) removed. One opencc process serves the whole batch.
Future<List<String>> normalizeAll(List<String> inputs) async {
  final simplified = await openccConvert(inputs, 't2s');
  return [
    for (final s in simplified)
      _foldFullWidth(s).toLowerCase().replaceAll(_stripped, ''),
  ];
}

/// Maps full-width ASCII variants (U+FF01..U+FF5E) to their ASCII forms so
/// that `Ａｂｃ` matches `abc`.
String _foldFullWidth(String s) => String.fromCharCodes([
  for (final c in s.runes) (c >= 0xFF01 && c <= 0xFF5E) ? c - 0xFEE0 : c,
]);
