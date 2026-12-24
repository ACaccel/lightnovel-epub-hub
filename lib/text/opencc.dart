import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The OpenCC command line tool that [openccConvert] runs. Each program sets
/// it once at startup from its configuration (`OPENCC_BIN`, read in
/// lib/config.dart). Until then, as in the tests, it is the tool
/// `OPENCC_BIN` names, else the one on the search path.
String openccBin = switch (Platform.environment['OPENCC_BIN']) {
  final bin? when bin.isNotEmpty => bin,
  _ => 'opencc',
};

/// Why the OpenCC tool at [bin] cannot be used, or null when it runs. Asked
/// once at startup: a missing tool would otherwise only show when the first
/// book is converted.
String? openccProblem(String bin) {
  try {
    final result = Process.runSync(bin, const ['--version']);
    return result.exitCode == 0 ? null : 'exited with ${result.exitCode}';
  } on ProcessException catch (e) {
    return e.message;
  }
}

/// A hung opencc would otherwise stall a job or the indexer for good. Two
/// minutes covers a whole book (about 1 MB converts in a few seconds) with
/// a wide margin; larger inputs get a second more per 100 KB.
Duration _timeoutFor(int payloadBytes) =>
    const Duration(minutes: 2) + Duration(seconds: payloadBytes ~/ 100000);

/// Converts every string in [inputs] with the OpenCC [config]
/// (e.g. `s2tw`, `t2s`) using a single opencc process.
///
/// Items may contain newlines: each item is JSON-encoded onto its own line
/// first. JSON escapes are ASCII, which OpenCC leaves untouched, so the
/// encoding survives the conversion and is decoded back afterwards.
Future<List<String>> openccConvert(
  List<String> inputs,
  String config, {
  Duration? timeout,
}) async {
  if (inputs.isEmpty) return const [];
  final payload = inputs.map(jsonEncode).join('\n');
  final process = await Process.start(openccBin, ['-c', '$config.json']);
  final limit = timeout ?? _timeoutFor(payload.length);
  var timedOut = false;
  // Covers the stdin write too: a hung opencc stops reading and would block it.
  final watchdog = Timer(limit, () {
    timedOut = true;
    process.kill(ProcessSignal.sigkill);
  });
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
  watchdog.cancel();
  final output = await stdoutFuture;
  if (timedOut) throw OpenccException('opencc did not finish within $limit');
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
  String toString() => message;
}
