import 'opencc.dart';

/// Script of a library file. Each has its own root folder, and folder and
/// file names are written in that script.
enum Script {
  traditional('繁體', 's2tw', 'tw'),
  simplified('简体', 'tw2s', 'original');

  /// Top-level folder under the library directory.
  final String root;

  /// OpenCC configuration that converts text into this script.
  final String opencc;

  /// Value stored in `downloads.variant`.
  final String variant;

  const Script(this.root, this.opencc, this.variant);

  static Script of({required bool traditional}) =>
      traditional ? Script.traditional : Script.simplified;

  static Script? fromVariant(String variant) =>
      {for (final s in values) s.variant: s}[variant];

  /// Converts [inputs] into this script.
  Future<List<String>> convert(List<String> inputs) =>
      openccConvert(inputs, opencc);
}
