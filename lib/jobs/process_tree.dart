import 'dart:io';

/// Ends [process] and the processes it started.
///
/// A job runs its engine as a child. On Linux the job's SIGTERM handler stops
/// the engine; Windows has no SIGTERM and does not end children with their
/// parent, so `taskkill /T` ends the whole tree there.
void killTree(Process process) {
  if (Platform.isWindows) {
    Process.runSync('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
  } else {
    process.kill();
  }
}
