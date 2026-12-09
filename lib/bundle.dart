import 'dart:io';

import 'package:path/path.dart' as p;

/// Root folder of the Windows build when this program runs from it, else
/// null.
///
/// The build keeps every executable in `bin\` (server, job, smoke) beside
/// `job.exe`, with the engines, OpenCC, web files and data folder next to
/// `bin\`. Defaults resolve against this root so the unzipped folder runs
/// with a double click and no environment variables.
final String? windowsBundleRoot = _detect();

String? _detect() {
  if (!Platform.isWindows) return null;
  final bin = p.dirname(Platform.resolvedExecutable);
  return File(p.join(bin, 'job.exe')).existsSync() ? p.dirname(bin) : null;
}

/// [relative] under [windowsBundleRoot], or null outside the bundle.
String? inBundle(String relative) =>
    windowsBundleRoot == null ? null : p.join(windowsBundleRoot!, relative);
