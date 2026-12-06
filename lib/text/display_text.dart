import 'opencc.dart';

typedef TextConverter = Future<List<String>> Function(List<String> inputs);

/// Converts site text (mostly Simplified) to Taiwan Traditional for display.
///
/// Results are cached because the UI polls the same titles repeatedly. Only
/// display strings go through here; identifiers sent back to the API (volume
/// names) stay in their original form.
class DisplayText {
  final TextConverter _convert;
  final int maxEntries;
  final Map<String, String> _cache = {};

  DisplayText({TextConverter? convert, this.maxEntries = 20000})
    : _convert = convert ?? ((inputs) => openccConvert(inputs, 's2tw'));

  /// Converts [texts] in one batch and returns a lookup that maps each of them
  /// to its display form. If conversion fails the lookup returns the input
  /// unchanged, so the UI degrades to Simplified instead of erroring.
  Future<String Function(String)> lookup(Iterable<String?> texts) async {
    final local = <String, String>{};
    final missing = <String>{};
    for (final t in texts) {
      if (t == null || t.isEmpty || local.containsKey(t)) continue;
      final hit = _cache[t];
      if (hit != null) {
        local[t] = hit;
      } else {
        missing.add(t);
      }
    }
    if (missing.isNotEmpty) {
      try {
        final list = missing.toList();
        final out = await _convert(list);
        if (_cache.length + list.length > maxEntries) _cache.clear();
        for (var i = 0; i < list.length; i++) {
          local[list[i]] = out[i];
          _cache[list[i]] = out[i];
        }
      } on Exception {
        // Fall back to the original text.
      }
    }
    return (String s) => local[s] ?? s;
  }
}
