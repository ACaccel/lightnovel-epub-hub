import '../text/display_text.dart';
import '../text/opencc.dart';

/// Converts a file or folder name to Traditional Chinese, keeping its
/// extension untouched.
Future<String> traditionalFileName(
  String name, {
  TextConverter? convert,
}) async {
  final dot = name.lastIndexOf('.');
  final hasExt = dot > 0 && dot < name.length - 1 && name.length - dot <= 6;
  final base = hasExt ? name.substring(0, dot) : name;
  final ext = hasExt ? name.substring(dot) : '';
  final converted = (await (convert ?? (i) => openccConvert(i, 's2tw'))([
    base,
  ])).single;
  return '$converted$ext';
}

final RegExp _unsafeChars = RegExp(r'[/\\:*?"<>|\x00-\x1F\x7F]');
const int _maxNameChars = 150;

/// Makes [name] usable as a file name on common file systems.
///
/// Replaces reserved and control characters with `_`, trims leading/trailing
/// dots and spaces, and limits the length by code points so surrogate pairs
/// are never split.
String safeFileName(String name) {
  var result = name.replaceAll(_unsafeChars, '_');
  result = _trim(result);
  final runes = result.runes.toList();
  if (runes.length > _maxNameChars) {
    result = _trim(String.fromCharCodes(runes.take(_maxNameChars)));
  }
  return result;
}

String _trim(String s) => s.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
