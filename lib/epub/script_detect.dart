import '../text/opencc.dart';

/// Ratio at or above which text counts as already Traditional.
const double traditionalThreshold = 0.6;

const int _maxSampleChars = 20000;

/// Whether the code point [r] is a CJK ideograph of the unified block or
/// its extension A, the characters that OpenCC converts.
bool isCjkIdeograph(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF);

/// Share of script-specific characters in [text] that are Traditional.
///
/// Characters whose Simplified and Traditional forms are identical carry no
/// signal and are ignored. Returns 0.5 when no distinguishing character is
/// found. Only the first ~20k CJK characters are examined.
Future<double> traditionalRatio(String text) async {
  final counts = <String, int>{};
  var seen = 0;
  for (final rune in text.runes) {
    if (!isCjkIdeograph(rune)) continue;
    final ch = String.fromCharCode(rune);
    counts[ch] = (counts[ch] ?? 0) + 1;
    if (++seen >= _maxSampleChars) break;
  }
  if (counts.isEmpty) return 0.5;

  // Per-character conversion keeps results aligned regardless of OpenCC
  // phrase rules that change string length.
  final chars = counts.keys.toList();
  final toSimplified = await openccConvert(chars, 't2s');
  final toTraditional = await openccConvert(chars, 's2tw');

  var trad = 0;
  var simp = 0;
  for (var i = 0; i < chars.length; i++) {
    final isTrad = toSimplified[i] != chars[i];
    final isSimp = toTraditional[i] != chars[i];
    // Characters that change in both directions are ambiguous.
    if (isTrad == isSimp) continue;
    if (isTrad) {
      trad += counts[chars[i]]!;
    } else {
      simp += counts[chars[i]]!;
    }
  }
  if (trad + simp == 0) return 0.5;
  return trad / (trad + simp);
}
