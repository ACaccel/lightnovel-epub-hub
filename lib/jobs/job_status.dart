/// The values of `jobs.status` and how a job moves between them.
///
/// ```
/// queued  -> running            the source's queue reaches it
/// queued <-> paused             the user pauses or resumes it
/// running -> paused             the user pauses it; its process is ended
/// running -> queued             the queue is paused, or the server stops
/// running -> done | failed      its process ends
/// queued | running | paused -> cancelled
/// ```
///
/// A job in [activeSql] can still run; one in [finishedSql] never changes
/// again and can be deleted or, when it failed or was cancelled, retried as
/// a new job.
abstract final class JobStatus {
  static const queued = 'queued';
  static const running = 'running';
  static const paused = 'paused';
  static const done = 'done';
  static const failed = 'failed';
  static const cancelled = 'cancelled';

  /// SQL list of the statuses of a job that has not ended.
  static const activeSql = "('$queued','$running','$paused')";

  /// SQL list of the statuses of a job that has ended.
  static const finishedSql = "('$done','$failed','$cancelled')";
}
