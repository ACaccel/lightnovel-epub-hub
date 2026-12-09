import 'dart:async';
import 'dart:io';

import '../engines/protocol.dart';
import 'probe_store.dart';

/// Runs an engine's `inspect` for some volumes of one book.
typedef Inspector =
    Stream<VolumeInspection> Function(
      String source,
      int bookId,
      List<String> volumes,
    );

/// Progress of one work's probing, as reported to its book page.
class ProbeStatus {
  final bool running;
  final int done;
  final int total;
  final int etaSeconds;

  /// Seconds until a source the work waits on may be asked again after it
  /// limited the request rate; 0 when nothing is paused.
  final int pausedSeconds;
  const ProbeStatus(
    this.running,
    this.done,
    this.total,
    this.etaSeconds, {
    this.pausedSeconds = 0,
  });
}

/// Samples volumes before they are downloaded (spec: pre-download probe).
///
/// One engine `inspect` process per source at a time, sources in parallel,
/// a few volumes per process so new requests and pauses apply quickly.
/// Volumes requested from a book page are probed only while that page keeps
/// polling (a lease); followed works are probed without one. A book lookup
/// someone is waiting for holds its source's probing (see [holdDuring]).
class ProbeService {
  final ProbeStore store;
  final Inspector inspect;

  /// Whether a source's engine can inspect.
  final bool Function(String source) supports;

  final Duration lease;
  final int batchSize;

  /// How long a source rests after its engine failed (e.g. rate limited).
  final Duration backoff;

  /// Pause between two engine processes of one source. Each process starts
  /// with a catalog request, which would otherwise follow the previous
  /// process's last request without the site's usual gap.
  final Duration batchGap;

  /// Seconds per volume assumed until a source has been measured (live:
  /// about 6 for bilinovel, 4 to 5 for wenku8).
  final double defaultSecondsPerVolume;

  /// Told how each probe batch went (null error for success).
  final void Function(String source, String? error)? onBatch;
  final DateTime Function() _now;

  final Map<String, _Book> _books = {};
  final Map<String, _Work> _works = {};

  /// Sources with a running engine process, and the books they work on.
  final Set<String> _busy = {};
  final Set<String> _runningBooks = {};
  final Map<String, DateTime> _restUntil = {};

  /// Book lookups in flight per source; no batch starts while any runs.
  final Map<String, int> _holds = {};

  /// Rate limits in a row per source; each one doubles the rest.
  final Map<String, int> _strikes = {};
  final Map<String, double> _secondsPerVolume = {};

  ProbeService({
    required this.store,
    required this.inspect,
    required this.supports,
    this.lease = const Duration(seconds: 30),
    this.batchSize = 2,
    this.backoff = const Duration(minutes: 2),
    this.batchGap = const Duration(seconds: 4),
    this.defaultSecondsPerVolume = 6,
    this.onBatch,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Starts or refreshes probing of a work for its book page. [books] maps
  /// each source of the work to its book; [workId] names the page.
  void request(String workId, Map<String, NovelInfo> books) {
    final now = _now();
    final work = _works[workId];
    final keep = work != null && _isRunning(work);
    final next = _Work({
      for (final e in books.entries) _bookKey(e.key, e.value.id),
    }, now);
    if (keep) {
      next.planned.addAll(work.planned);
      next.finished.addAll(work.finished);
    }
    _works[workId] = next;
    for (final e in books.entries) {
      final book = _plan(e.key, e.value, needsLease: true);
      if (book == null) continue;
      book.leaseUntil = now.add(lease);
      book.requestedAt = now;
      next.planned.addAll(book.tasks.map((t) => t.id));
    }
    _cleanUp();
    for (final s in books.keys) {
      _pump(s);
    }
  }

  /// Keeps a work's probing alive while its page polls.
  void touch(String workId) {
    final work = _works[workId];
    if (work == null) return;
    final until = _now().add(lease);
    for (final key in work.books) {
      final book = _books[key];
      if (book == null) continue;
      book.leaseUntil = until;
      _pump(book.source);
    }
  }

  /// Probes [volumes] of a followed book in the background.
  void requestFollowed(
    String source,
    NovelInfo info,
    Iterable<String> volumes,
  ) {
    final names = volumes.toSet();
    _plan(source, info, needsLease: false, only: (v) => names.contains(v.name));
    _pump(source);
  }

  /// Starts no new batch of [source] until [lookup] completes.
  ///
  /// Sites limit requests per address, so background sampling would make a
  /// person's book lookup wait out a rate limit (wenku8 answers with HTTP 429
  /// and its engine sleeps 15 s or more). A batch already running finishes.
  void holdDuring(String source, Future<Object?> lookup) {
    _holds.update(source, (n) => n + 1, ifAbsent: () => 1);
    void release() {
      final left = _holds.update(source, (n) => n - 1);
      if (left > 0) return;
      _holds.remove(source);
      _pump(source);
    }

    lookup.then((_) => release(), onError: (Object _) => release());
  }

  /// Volume names of a book still waiting for (or in) a probe.
  Set<String> pending(String source, int bookId) => {
    for (final t in _books[_bookKey(source, bookId)]?.tasks ?? const <_Task>[])
      t.volume.name,
  };

  ProbeStatus status(String workId) {
    final work = _works[workId];
    if (work == null) return const ProbeStatus(false, 0, 0, 0);
    final remaining = <String, int>{};
    for (final key in work.books) {
      final book = _books[key];
      if (book == null) continue;
      final open = book.tasks.where((t) => work.planned.contains(t.id)).length;
      if (open > 0) {
        remaining[book.source] = (remaining[book.source] ?? 0) + open;
      }
    }
    var eta = 0.0;
    var paused = Duration.zero;
    final now = _now();
    for (final e in remaining.entries) {
      final perVolume = _secondsPerVolume[e.key] ?? defaultSecondsPerVolume;
      final rest = _restUntil[e.key]?.difference(now) ?? Duration.zero;
      if (rest > paused) paused = rest;
      final seconds =
          e.value * perVolume + (rest.isNegative ? 0 : rest.inSeconds);
      if (seconds > eta) eta = seconds;
    }
    return ProbeStatus(
      remaining.isNotEmpty,
      work.finished.length,
      work.planned.length,
      eta.ceil(),
      pausedSeconds: paused.inSeconds,
    );
  }

  bool _isRunning(_Work work) => work.books.any(
    (key) =>
        _books[key]?.tasks.any((t) => work.planned.contains(t.id)) ?? false,
  );

  /// Queues the stale volumes of one book: the first and latest volume
  /// first (a sample of the whole book), then the rest in list order.
  _Book? _plan(
    String source,
    NovelInfo info, {
    required bool needsLease,
    bool Function(VolumeInfo)? only,
  }) {
    // A withdrawn book has no text to sample.
    if (!supports(source) || info.blocked) return null;
    final key = _bookKey(source, info.id);
    final book = _books[key] ??= _Book(source, info.id);
    final volumes = info.volumes;
    final ordered = [
      if (volumes.isNotEmpty) volumes.first,
      if (volumes.length > 1) volumes.last,
      if (volumes.length > 2) ...volumes.sublist(1, volumes.length - 1),
    ].where(only ?? (_) => true).toList();
    final queued = {for (final t in book.tasks) t.volume.key: t};
    final tasks = <_Task>[];
    for (final v in store.stale(source, info.id, ordered)) {
      final existing = queued.remove(v.key);
      tasks.add(
        _Task(
          source,
          info.id,
          v,
          needsLease: needsLease && (existing?.needsLease ?? true),
        ),
      );
    }
    // Tasks not part of this plan keep their place after it.
    book.tasks
      ..clear()
      ..addAll(tasks)
      ..addAll(queued.values);
    return book;
  }

  /// Starts the next batch of [source] unless one is running.
  void _pump(String source) {
    if (_busy.contains(source) || _holds.containsKey(source)) return;
    final now = _now();
    final rest = _restUntil[source];
    if (rest != null && rest.isAfter(now)) return;
    final candidates = _books.values
        .where((b) => b.source == source && b.eligible(now).isNotEmpty)
        .toList();
    if (candidates.isEmpty) return;
    // Pages people are looking at first, the most recently opened first.
    candidates.sort((a, b) {
      final aLeased = a.leased(now), bLeased = b.leased(now);
      if (aLeased != bLeased) return aLeased ? -1 : 1;
      return b.requestedAt.compareTo(a.requestedAt);
    });
    final book = candidates.first;
    final batch = book.eligible(now).take(batchSize).toList();
    _busy.add(source);
    _runningBooks.add(_bookKey(source, book.bookId));
    unawaited(
      _run(book, batch).whenComplete(() async {
        await Future<void>.delayed(batchGap);
        _busy.remove(source);
        _runningBooks.remove(_bookKey(source, book.bookId));
        _cleanUp();
        _pump(source);
      }),
    );
  }

  Future<void> _run(_Book book, List<_Task> batch) async {
    final started = DateTime.now();
    final byName = {for (final t in batch) t.volume.name: t};
    var count = 0;
    try {
      await for (final result in inspect(
        book.source,
        book.bookId,
        byName.keys.toList(),
      )) {
        final task = byName.remove(result.volume);
        if (task == null) continue;
        store.save(book.source, book.bookId, task.volume, result);
        _finish(book, task);
        count++;
      }
      // A volume the engine skipped is its own problem, not the book's.
      for (final task in byName.values) {
        _fail(book, task, '引擎沒有回報這一卷');
      }
      _strikes.remove(book.source);
      onBatch?.call(book.source, null);
    } catch (e) {
      stderr.writeln('probe ${book.source}/${book.bookId} failed: $e');
      onBatch?.call(book.source, errorText(e));
      final limited = _isRateLimit(e);
      if (!limited) {
        // An engine-level failure (catalog, site down) would repeat for the
        // rest of the book: record it once for every queued volume.
        for (final task in [...book.tasks]) {
          _fail(book, task, errorText(e));
        }
      }
      // A rate limit leaves everything queued for after the rest, which
      // doubles with each limit in a row (up to 16 times).
      final strikes = limited ? (_strikes[book.source] ?? 0) + 1 : 1;
      if (limited) _strikes[book.source] = strikes;
      final rest = backoff * (1 << (strikes - 1).clamp(0, 4));
      _restUntil[book.source] = _now().add(rest);
      Timer(rest, () => _pump(book.source));
    }
    if (count > 0) {
      final seconds =
          DateTime.now().difference(started).inMilliseconds / 1000 / count;
      final previous = _secondsPerVolume[book.source];
      _secondsPerVolume[book.source] = previous == null
          ? seconds
          : previous * 0.7 + seconds * 0.3;
    }
  }

  static bool _isRateLimit(Object e) => '$e'.contains('429');

  void _fail(_Book book, _Task task, String error) {
    store.save(
      book.source,
      book.bookId,
      task.volume,
      VolumeInspection(volume: task.volume.name, error: error),
    );
    _finish(book, task);
  }

  void _finish(_Book book, _Task task) {
    // By id: a new request may have replaced the task objects meanwhile.
    book.tasks.removeWhere((t) => t.id == task.id);
    for (final work in _works.values) {
      if (work.planned.contains(task.id)) work.finished.add(task.id);
    }
  }

  /// Forgets finished books, books whose page has been gone for a while,
  /// and works nobody has asked about for a day.
  void _cleanUp() {
    final now = _now();
    final forgetAfter = lease * 20;
    _books.removeWhere((key, b) {
      if (_runningBooks.contains(key)) return false;
      b.tasks.removeWhere(
        (t) =>
            t.needsLease &&
            (b.leaseUntil == null ||
                now.difference(b.leaseUntil!) > forgetAfter),
      );
      return b.tasks.isEmpty;
    });
    _works.removeWhere(
      (_, w) => now.difference(w.createdAt) > const Duration(days: 1),
    );
  }

  static String _bookKey(String source, int id) => '$source:$id';
}

class _Task {
  final String source;
  final int bookId;
  final VolumeInfo volume;

  /// Probed only while the book's page polls.
  final bool needsLease;

  _Task(this.source, this.bookId, this.volume, {required this.needsLease});

  String get id => '$source:$bookId:${volume.key}';
}

class _Book {
  final String source;
  final int bookId;
  final List<_Task> tasks = [];
  DateTime? leaseUntil;
  DateTime requestedAt = DateTime.fromMillisecondsSinceEpoch(0);

  _Book(this.source, this.bookId);

  bool leased(DateTime now) => leaseUntil != null && leaseUntil!.isAfter(now);

  Iterable<_Task> eligible(DateTime now) =>
      tasks.where((t) => !t.needsLease || leased(now));
}

class _Work {
  final Set<String> books;
  final DateTime createdAt;
  final Set<String> planned = {};
  final Set<String> finished = {};
  _Work(this.books, this.createdAt);
}
