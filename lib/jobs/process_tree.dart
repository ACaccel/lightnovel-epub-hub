import 'dart:io';

/// Ends [process] and the processes it started.
///
/// A job runs its engine as a child. On Linux the job's SIGTERM handler stops
/// the engine; Windows has no SIGTERM and does not end children with their
/// parent, so `taskkill /T` ends the whole tree there.
void killTree(Process process) {
  if (Platform.isWindows) {
    final result = Process.runSync(_taskkill, [
      '/PID',
      '${process.pid}',
      '/T',
      '/F',
    ]);
    // 128: the process had already ended, which is what was asked for.
    if (result.exitCode != 0 && result.exitCode != 128) {
      stderr.writeln(
        'taskkill of process ${process.pid} exited with ${result.exitCode}: '
        '${'${result.stderr}'.trim()}',
      );
    }
  } else {
    process.kill();
  }
}

/// The system's taskkill by full path: a bare name is looked up in the
/// working directory first, where a stray `taskkill.exe` would run instead.
String get _taskkill {
  final root = Platform.environment['SystemRoot'];
  return '${root == null || root.isEmpty ? r'C:\Windows' : root}'
      r'\System32\taskkill.exe';
}
