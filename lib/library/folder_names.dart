import 'package:path/path.dart' as p;

import '../epub/file_name.dart';
import '../text/display_text.dart';
import '../text/script.dart';

/// Library folder for a book in [script].
Future<String> libraryFolderName(
  String title,
  Script script, {
  TextConverter? convert,
}) async => safeFileName((await (convert ?? script.convert)([title])).single);

/// EPUB file name in [script]; the extension is kept as is.
Future<String> libraryFileName(
  String upstreamName,
  Script script, {
  TextConverter? convert,
}) async {
  final name = safeFileName(upstreamName);
  final ext = p.extension(name);
  final base = p.basenameWithoutExtension(name);
  return safeFileName(
    '${(await (convert ?? script.convert)([base])).single}$ext',
  );
}

/// Library path (relative to the library directory) of a new file. Stored
/// paths always use `/`, so a database moves between Linux and Windows.
Future<String> libraryPath(
  String title,
  String upstreamName,
  Script script, {
  TextConverter? convert,
}) async => p.posix.join(
  script.root,
  await libraryFolderName(title, script, convert: convert),
  await libraryFileName(upstreamName, script, convert: convert),
);

/// The book folder of a stored library path (script root, book folder,
/// file, as [libraryPath] builds it); the first part of a shorter path.
String bookFolderOf(String path) {
  final parts = p.posix.split(path);
  return parts.length > 2 ? parts[1] : parts.first;
}

/// EPUB name before script conversion, following upstream bili_novel_packer
/// so names stay the same across engines: the volume name when it already
/// starts with the title, otherwise "title volume"; a merged file is named
/// after the title alone.
String epubFileName(String title, List<String> volumeNames) {
  final t = safeFileName(title);
  if (volumeNames.length != 1) return '$t.epub';
  final v = safeFileName(volumeNames.single, fallback: '');
  if (v.isEmpty || v == t) return '$t.epub';
  return v.startsWith(t) ? '$v.epub' : '$t $v.epub';
}
