import 'dart:convert';
import 'dart:io';

import '../bundle.dart';

/// Path of the OpenCC command line tool; overridable for non-standard
/// installs. The Windows build carries its own copy.
final String _openccBin =
    Platform.environment['OPENCC_BIN'] ??
    inBundle(r'opencc\bin\opencc.exe') ??
    'opencc';

/// Converts every string in [inputs] with the OpenCC [config]
/// (e.g. `s2tw`, `t2s`) using a single opencc process.
///
/// Items may contain newlines: each item is JSON-encoded onto its own line
/// first. JSON escapes are ASCII, which OpenCC leaves untouched, so the
/// encoding survives the conversion and is decoded back afterwards.
Future<List<String>> openccConvert(List<String> inputs, String config) async {
  if (inputs.isEmpty) return const [];
  final payload = inputs.map(jsonEncode).join('\n');
  final process = await Process.start(_openccBin, ['-c', '$config.json']);
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  try {
    process.stdin.add(utf8.encode(payload));
    await process.stdin.close();
  } on IOException {
    // opencc exits before reading when the configuration is bad; its exit
    // code and stderr below say why.
  }
  final exitCode = await process.exitCode;
  final output = await stdoutFuture;
  if (exitCode != 0) {
    throw OpenccException(
      'opencc exited with $exitCode: ${await stderrFuture}',
    );
  }
  final lines = const LineSplitter().convert(output);
  if (lines.length != inputs.length) {
    throw OpenccException(
      'opencc returned ${lines.length} lines for ${inputs.length} inputs',
    );
  }
  return [for (final line in lines) jsonDecode(line) as String];
}

class OpenccException implements Exception {
  final String message;
  OpenccException(this.message);

  @override
  String toString() => 'OpenccException: $message';
}
