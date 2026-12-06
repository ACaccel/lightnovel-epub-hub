import 'package:path/path.dart' as p;

import '../epub/file_name.dart';
import '../text/display_text.dart';
import '../text/opencc.dart';

Future<List<String>> _s2tw(List<String> inputs) =>
    openccConvert(inputs, 's2tw');

/// Library folder for a book. Always Traditional so both variants of a book
/// share one folder; only file names follow the script of their content.
Future<String> libraryFolderName(
  String title, {
  TextConverter convert = _s2tw,
}) async => safeFileName((await convert([title])).single);

/// EPUB file name for one variant. Traditional files get the converted name;
/// Simplified files keep the site's name, marked with （簡） when it would
/// otherwise collide with the Traditional file. Vertical files get （直排）.
Future<String> libraryFileName(
  String upstreamName, {
  required bool traditional,
  bool vertical = false,
  TextConverter convert = _s2tw,
}) async {
  final original = safeFileName(upstreamName);
  final converted = safeFileName(
    await traditionalFileName(original, convert: convert),
  );
  final base = p.basenameWithoutExtension(original);
  final ext = p.extension(original);
  final name = traditional
      ? converted
      : converted != original
      ? original
      : '$base（簡）$ext';
  if (!vertical) return name;
  return '${p.basenameWithoutExtension(name)}（直排）${p.extension(name)}';
}
