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
/// otherwise collide with the Traditional file.
Future<String> libraryFileName(
  String upstreamName, {
  required bool traditional,
  TextConverter convert = _s2tw,
}) async {
  final original = safeFileName(upstreamName);
  final converted = safeFileName(
    await traditionalFileName(original, convert: convert),
  );
  if (traditional) return converted;
  if (converted != original) return original;
  return '${p.basenameWithoutExtension(original)}（簡）${p.extension(original)}';
}

/// EPUB name before script conversion, following upstream bili_novel_packer
/// so names stay the same across engines: the volume name when it already
/// starts with the title, otherwise "title volume"; a merged file is named
/// after the title alone.
String epubFileName(String title, List<String> volumeNames) {
  final t = safeFileName(title);
  if (volumeNames.length != 1) return '$t.epub';
  final v = safeFileName(volumeNames.single);
  if (v.isEmpty || v == t) return '$t.epub';
  return v.startsWith(t) ? '$v.epub' : '$t $v.epub';
}
