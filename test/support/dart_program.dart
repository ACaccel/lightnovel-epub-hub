import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// The command that runs the Dart program [source]: the stand-in engines and
/// jobs of the tests, which must run on Linux and Windows alike (no shell
/// scripts).
///
/// Each distinct source is compiled to kernel once and cached in the system
/// temp directory, so a test run pays about a second per program the first
/// time and nothing after.
Future<List<String>> dartProgram(String source) async {
  final dir = Directory(p.join(Directory.systemTemp.path, 'lneh-test-programs'))
    ..createSync(recursive: true);
  final hash = sha1.convert(utf8.encode(source)).toString().substring(0, 16);
  final dill = File(p.join(dir.path, '$hash.dill'));
  if (!dill.existsSync()) {
    // Test files run in parallel: each compiles into its own name and the
    // rename makes the finished file appear at once.
    final unique = '$hash-$pid-${DateTime.now().microsecondsSinceEpoch}';
    final dart = File(p.join(dir.path, '$unique.dart'))
      ..writeAsStringSync(source);
    final out = '${p.join(dir.path, unique)}.dill';
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'kernel',
      '--verbosity=error',
      dart.path,
      '-o',
      out,
    ]);
    dart.deleteSync();
    if (result.exitCode != 0) {
      throw StateError('cannot compile test program: ${result.stderr}');
    }
    try {
      File(out).renameSync(dill.path);
    } on FileSystemException {
      // Another test file finished the same program first.
      if (!dill.existsSync()) rethrow;
      File(out).deleteSync();
    }
  }
  return [Platform.resolvedExecutable, dill.path];
}
