import '../text/opencc.dart';

final _stripped = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// Normalizes strings for matching: Japanese kanji forms and Traditional
/// to Simplified (bilinovel often keeps an author's 読 or 広 where wenku8
/// writes 读 or 广), lowercase, and everything except letters and digits
/// (whitespace, punctuation of any width) removed. Two opencc processes
/// serve the whole batch.
///
/// Changing these rules requires bumping `catalogKeysVersion`.
Future<List<String>> normalizeAll(List<String> inputs) async {
  final simplified = await openccConvert(
    await openccConvert(inputs, 'jp2t'),
    't2s',
  );
  return [
    for (final s in simplified)
      _foldVariants(s).toLowerCase().replaceAll(_stripped, ''),
  ];
}

/// Maps full-width ASCII variants (U+FF01..U+FF5E) and the styled letters
/// and digits of the Mathematical Alphanumeric Symbols block (U+1D400..
/// U+1D7FF) to plain ASCII, so that `Ａｂｃ` matches `abc` and "无限的 𝓲"
/// matches "无限的i".
String _foldVariants(String s) =>
    String.fromCharCodes([for (final c in s.runes) _foldRune(c)]);

int _foldRune(int c) {
  if (c >= 0xFF01 && c <= 0xFF5E) return c - 0xFEE0;
  // Bold, italic, script and the other styles: A-Z then a-z per style.
  if (c >= 0x1D400 && c <= 0x1D6A3) {
    final i = (c - 0x1D400) % 52;
    return i < 26 ? 0x41 + i : 0x61 + i - 26;
  }
  if (c == 0x1D6A4) return 0x69; // dotless i
  if (c == 0x1D6A5) return 0x6A; // dotless j
  if (c >= 0x1D7CE && c <= 0x1D7FF) return 0x30 + (c - 0x1D7CE) % 10;
  return c;
}
