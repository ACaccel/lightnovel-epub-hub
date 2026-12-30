import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../db.dart';
import '../engines/protocol.dart';
import '../jobs/job_runner.dart';
import 'upstream_check.dart';

/// Latest release of this project, which the Windows build updates from.
final defaultReleaseFeed = Uri.parse(
  'https://api.github.com/repos/ACaccel/lightnovel-epub-hub/releases/latest',
);

/// The Windows zip of a release; its version is in the name.
final _assetName = RegExp(
  r'^lightnovel-epub-hub-(\d+\.\d+\.\d+)-windows-x64\.zip$',
);

/// Files every release folder has; a staged release without them is refused.
const _requiredFiles = ['lightnovel-epub-hub.exe', 'bin/server.exe', 'VERSION'];

/// Top folder of the release zip.
const _zipRoot = 'lightnovel-epub-hub';

/// The stdout line that asks the app window to install a staged release.
const updateReadyPrefix = 'update-ready ';

enum UpdateState { idle, checking, downloading, ready, applying }

/// A release as the GitHub API describes it.
class Release {
  final String version;
  final String notes;
  final String pageUrl;

  /// The Windows zip and its SHA-256; null when the release has none, which
  /// leaves only the manual way (the release page).
  final ({Uri url, int size, String sha256})? asset;

  const Release({
    required this.version,
    required this.notes,
    required this.pageUrl,
    this.asset,
  });

  factory Release.fromApi(Map<String, Object?> json) {
    final tag = json['tag_name'] as String? ?? '';
    ({Uri url, int size, String sha256})? asset;
    for (final a in (json['assets'] as List? ?? const []).cast<Map>()) {
      final m = _assetName.firstMatch(a['name'] as String? ?? '');
      final digest = a['digest'] as String? ?? '';
      final url = Uri.tryParse(a['browser_download_url'] as String? ?? '');
      if (m == null || !digest.startsWith('sha256:') || url == null) continue;
      asset = (
        url: url,
        size: a['size'] as int? ?? 0,
        sha256: digest.substring('sha256:'.length).toLowerCase(),
      );
    }
    return Release(
      version: tag.startsWith('v') ? tag.substring(1) : tag,
      notes: json['body'] as String? ?? '',
      pageUrl: json['html_url'] as String? ?? '',
      asset: asset,
    );
  }

  factory Release.fromJson(Map<String, Object?> json) => Release(
    version: json['version'] as String,
    notes: json['notes'] as String? ?? '',
    pageUrl: json['pageUrl'] as String? ?? '',
    asset: json['asset'] is Map
        ? (
            url: Uri.parse((json['asset'] as Map)['url'] as String),
            size: (json['asset'] as Map)['size'] as int,
            sha256: (json['asset'] as Map)['sha256'] as String,
          )
        : null,
  );

  Map<String, Object?> toJson() => {
    'version': version,
    'notes': notes,
    'pageUrl': pageUrl,
    'asset': asset == null
        ? null
        : {
            'url': asset!.url.toString(),
            'size': asset!.size,
            'sha256': asset!.sha256,
          },
  };
}

class AppUpdateException implements Exception {
  final String message;
  const AppUpdateException(this.message);
  @override
  String toString() => message;
}

/// Updates the Windows build from the latest GitHub release.
///
/// The server finds, downloads, verifies and unpacks the release under
/// `DATA_DIR/update/`; installing it is the app window's job, since a
/// running program cannot replace its own files on Windows. [apply] pauses
/// the download queue, backs up the database and prints
/// `update-ready <folder>`; the window then quits and a copy of it swaps
/// the program files (docs/architecture.md, "需要知道的行為" and
/// the 關鍵決策 entry on Windows updates).
class AppUpdater {
  final Database db;
  final String bundleRoot;
  final String dataDir;

  /// Version of the running build, from the bundle's `VERSION` file.
  final String current;
  final JobRunner runner;

  /// True while an import applies or the library moves; no update then.
  final bool Function() busy;

  /// Writes a line on stdout for the app window.
  final void Function(String line) announce;
  final Uri feed;
  final http.Client _http;

  /// How long the release zip's server may take to start answering; a
  /// stalled connection otherwise keeps the state at downloading for good.
  final Duration responseTimeout;

  /// Whether the program folder can be written, which installing needs (it
  /// cannot under Program Files without elevation).
  late final bool writable = _probeWritable();

  /// Version this start replaced, read once at startup.
  String? _updatedFrom;

  var _state = UpdateState.idle;
  int _received = 0;
  int _total = 0;
  String? _error;
  String? _staged;
  String? _unreadableLatest;

  static const _kvAuto = 'appUpdate.auto';
  static const _kvLatest = 'appUpdate.latest';
  static const _kvCheckedAt = 'appUpdate.checkedAt';
  static const _kvFrom = 'appUpdate.from';
  static const _kvResume = 'appUpdate.resume';

  /// The `kv` keys that describe this installation's own update, not the
  /// user's data: an import keeps them as they are here. The release an
  /// export recorded carries the address and checksum of the zip to
  /// install, so taking it over would let a crafted export choose what the
  /// update button downloads and runs.
  static const installationKeys = [_kvLatest, _kvCheckedAt, _kvFrom, _kvResume];
  static const _timedOut = '下載更新逾時，請稍後再試';

  AppUpdater(
    this.db, {
    required this.bundleRoot,
    required this.dataDir,
    required this.current,
    required this.runner,
    required this.busy,
    required this.announce,
    Uri? feed,
    http.Client? client,
    this.responseTimeout = const Duration(seconds: 30),
  }) : feed = feed ?? defaultReleaseFeed,
       _http = client ?? http.Client();

  String get updateDir => p.join(dataDir, 'update');
  String get stagedDir => p.join(updateDir, 'staged');
  String get stagedRoot => p.join(stagedDir, _zipRoot);
  String get databaseBackup => p.join(updateDir, 'app.db.bak');
  String get _download => p.join(updateDir, 'download.zip');

  /// A development build (0.0.0) only checks when asked.
  bool get _released => current != '0.0.0';

  bool get autoCheck => kvGet(db, _kvAuto) != '0';

  set autoCheck(bool on) =>
      on ? kvDelete(db, _kvAuto) : kvSet(db, _kvAuto, '0');

  Release? get latest {
    final raw = kvGet(db, _kvLatest);
    if (raw == null) return null;
    try {
      return Release.fromJson(jsonDecode(raw) as Map<String, Object?>);
    } on Object catch (e) {
      // Written by another version in another shape; the next check
      // replaces it. Status polls read this every few seconds, so one
      // unreadable value is logged once.
      if (_unreadableLatest != raw) {
        _unreadableLatest = raw;
        stderr.writeln('stored release data is unreadable: $e');
      }
      return null;
    }
  }

  bool get _available {
    final l = latest;
    return l != null && compareVersions(l.version, current) > 0;
  }

  /// Runs once at startup, before the queue starts: finishes what an update
  /// left behind.
  void onStart() {
    final from = kvGet(db, _kvFrom);
    if (from != null && from != current) _updatedFrom = from;
    kvDelete(db, _kvFrom);
    // The update paused the queue; this start (the new version, or the old
    // one after a rollback) lets it run again.
    if (kvGet(db, _kvResume) != null) {
      kvDelete(db, _kvResume);
      runner.resumeQueue();
    }
    // The updater keeps the database backup until it has seen this version's
    // window signal (up to 2 min) and may still roll back until then; wait
    // well past that before removing its leftovers.
    Timer(const Duration(minutes: 10), _cleanUp);
  }

  /// Short form for `/api/status`, polled often.
  Map<String, Object?> summary() => {
    'current': current,
    'latest': latest?.version,
    'available': _available,
    'state': _state.name,
    'updatedFrom': _updatedFrom,
  };

  Map<String, Object?> status() {
    final l = latest;
    return {
      ...summary(),
      'notes': _available ? l!.notes : null,
      'pageUrl': l?.pageUrl,
      'canInstall': _available && l!.asset != null && writable,
      'writable': writable,
      'auto': autoCheck,
      'checkedAt': kvGet(db, _kvCheckedAt),
      'received': _received,
      'total': _total,
      'error': _error,
    };
  }

  /// The daily automatic check.
  Future<void> checkIfDue() async {
    if (!_released || !autoCheck || _state != UpdateState.idle) return;
    final at = DateTime.tryParse(kvGet(db, _kvCheckedAt) ?? '');
    if (at != null &&
        DateTime.now().toUtc().difference(at) < const Duration(hours: 24)) {
      return;
    }
    try {
      await check();
    } on AppUpdateException {
      // Network trouble only delays the notice; the next tick retries.
    }
  }

  /// Asks GitHub for the latest release.
  Future<void> check() async {
    if (_state != UpdateState.idle) return;
    _state = UpdateState.checking;
    _error = null;
    try {
      final http.Response res;
      try {
        res = await _http
            .get(feed, headers: _headers)
            .timeout(const Duration(seconds: 20));
      } on Exception {
        throw const AppUpdateException('無法連線到 GitHub，請稍後再試');
      }
      if (res.statusCode != 200) {
        throw AppUpdateException('GitHub 回應 HTTP ${res.statusCode}，請稍後再試');
      }
      final Release release;
      try {
        release = Release.fromApi(
          jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, Object?>,
        );
      } on Object {
        throw const AppUpdateException('看不懂 GitHub 的回應');
      }
      if (compareVersions(release.version, '0.0.0') < 0) {
        throw const AppUpdateException('看不懂 GitHub 的回應');
      }
      kvSet(db, _kvLatest, jsonEncode(release.toJson()));
      kvSet(db, _kvCheckedAt, nowIso());
    } on AppUpdateException catch (e) {
      _error = e.message;
      rethrow;
    } finally {
      // Ends only the check's own state, never one set meanwhile.
      if (_state == UpdateState.checking) _state = UpdateState.idle;
    }
  }

  /// Downloads, verifies and unpacks the latest release in the background.
  void startDownload() {
    final release = latest;
    if (!_available || release?.asset == null) {
      throw const AppUpdateException('沒有可以自動安裝的新版本');
    }
    if (!writable) {
      throw const AppUpdateException('程式所在的資料夾無法寫入，請到下載頁手動更新');
    }
    if (_state == UpdateState.downloading || _state == UpdateState.applying) {
      return;
    }
    // A download started during a check would see its state reset when the
    // check ends, letting a second download delete its staging folder.
    if (_state == UpdateState.checking) {
      throw const AppUpdateException('正在檢查更新，請稍後再試');
    }
    if (_state == UpdateState.ready && _staged == release!.version) return;
    _state = UpdateState.downloading;
    _error = null;
    unawaited(
      _downloadAndStage(release!).then(
        (_) {
          _staged = release.version;
          _state = UpdateState.ready;
        },
        onError: (Object e) {
          _error = e is AppUpdateException
              ? e.message
              : '下載更新失敗：${errorText(e)}';
          _state = UpdateState.idle;
          _deleteQuietly(_download);
          _deleteQuietly(stagedDir);
        },
      ),
    );
  }

  Future<void> _downloadAndStage(Release release) async {
    final asset = release.asset!;
    Directory(updateDir).createSync(recursive: true);
    _deleteQuietly(stagedDir);
    _received = 0;
    _total = asset.size;

    final http.StreamedResponse res;
    try {
      res = await _http
          .send(
            http.Request('GET', asset.url)
              ..headers.addAll({
                ..._headers,
                // The file itself; the GitHub JSON type is for API calls.
                'Accept': 'application/octet-stream',
              }),
          )
          .timeout(responseTimeout);
    } on TimeoutException {
      throw const AppUpdateException(_timedOut);
    }
    if (res.statusCode != 200) {
      throw AppUpdateException('下載更新失敗：HTTP ${res.statusCode}');
    }
    if (res.contentLength != null) _total = res.contentLength!;
    final out = File(_download).openWrite();
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    try {
      await for (final chunk in res.stream.timeout(
        const Duration(seconds: 60),
      )) {
        out.add(chunk);
        hasher.add(chunk);
        _received += chunk.length;
      }
    } on TimeoutException {
      throw const AppUpdateException(_timedOut);
    } finally {
      await out.close();
      hasher.close();
    }
    if ('${digest.value}' != asset.sha256) {
      throw const AppUpdateException('下載的檔案和 GitHub 公布的雜湊值不符，已捨棄');
    }

    await _extract(_download, stagedDir);
    _deleteQuietly(_download);
    _checkStaged(release.version);
  }

  /// Throws unless the staged folder holds a whole release of [version].
  void _checkStaged(String version) {
    for (final f in _requiredFiles) {
      if (!File(p.join(stagedRoot, f)).existsSync()) {
        throw AppUpdateException('新版缺少 $f，無法安裝');
      }
    }
    final staged = File(p.join(stagedRoot, 'VERSION')).readAsStringSync();
    if (staged.trim() != version) {
      throw const AppUpdateException('新版的版本號和發布資訊不符，無法安裝');
    }
  }

  /// Unpacks [zip] into [dir], refusing entries that would land outside it.
  static Future<void> _extract(String zip, String dir) async {
    final input = InputFileStream(zip);
    try {
      final archive = ZipDecoder().decodeStream(input);
      for (final entry in archive) {
        final name = entry.name.replaceAll(r'\', '/');
        final target = p.normalize(p.join(dir, name));
        // Checked on every platform alike: a drive letter or a colon (an
        // NTFS stream such as Zone.Identifier) is never in a release name.
        if (p.posix.isAbsolute(name) ||
            name.contains(':') ||
            !p.isWithin(dir, target)) {
          throw AppUpdateException('更新檔含有不安全的路徑：${entry.name}');
        }
        if (!entry.isFile) {
          Directory(target).createSync(recursive: true);
          continue;
        }
        Directory(p.dirname(target)).createSync(recursive: true);
        final out = OutputFileStream(target);
        try {
          entry.writeContent(out);
        } finally {
          out.closeSync();
        }
        // Let requests in between files.
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      input.closeSync();
    }
  }

  /// Hands the staged release to the app window. Returns once the window
  /// has been told; it then stops this server.
  Future<void> apply() async {
    if (_state != UpdateState.ready || _staged == null) {
      throw const AppUpdateException('新版還沒下載完成');
    }
    if (busy()) {
      throw const AppUpdateException('正在套用匯入或搬移書庫，完成後再更新');
    }
    // The window installs whatever the folder holds, so make sure it is
    // still the whole release (cleanup or the user may have removed files).
    try {
      _checkStaged(_staged!);
    } on Object catch (e) {
      _staged = null;
      _state = UpdateState.idle;
      _error = e is AppUpdateException
          ? '${e.message}，請重新下載'
          : '暫存的新版無法讀取，請重新下載';
      _deleteQuietly(stagedDir);
      throw AppUpdateException(_error!);
    }
    _state = UpdateState.applying;
    var paused = false;
    try {
      // Downloads stop now and go on after the restart (see onStart); a
      // queue the user paused stays paused.
      if (!runner.queuePaused) {
        kvSet(db, _kvResume, '1');
        runner.pauseQueue();
        paused = true;
      }
      for (var i = 0; i < 100 && runner.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      // Taken before the version mark below, so an old version restored
      // from it does not report an update.
      _deleteQuietly(databaseBackup);
      db.execute('VACUUM INTO ?', [databaseBackup]);
      kvSet(db, _kvFrom, current);
    } on Object catch (e) {
      // Nothing was handed over: downloads go on as before.
      _state = UpdateState.ready;
      _deleteQuietly(databaseBackup);
      if (paused) {
        kvDelete(db, _kvResume);
        runner.resumeQueue();
      }
      throw AppUpdateException(
        '無法在更新前備份資料庫，可能是磁碟空間不足，已取消更新：'
        '${e is SqliteException ? e.message : e}',
      );
    }
    announce('$updateReadyPrefix$stagedRoot');
  }

  /// Removes what an update left in `update/`. The database backup stays
  /// until the next update replaces it, in case a problem with the new
  /// version shows only later.
  void _cleanUp() {
    if (_state != UpdateState.idle) return;
    for (final name in ['staged', 'previous', 'updater', 'download.zip']) {
      _deleteQuietly(p.join(updateDir, name));
    }
  }

  bool _probeWritable() {
    final probe = File(p.join(bundleRoot, '.update-check'));
    try {
      probe.writeAsStringSync('');
      probe.deleteSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Map<String, String> get _headers => {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'lightnovel-epub-hub/$current',
  };

  static void _deleteQuietly(String path) {
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return;
      if (type == FileSystemEntityType.directory) {
        Directory(path).deleteSync(recursive: true);
      } else {
        File(path).deleteSync();
      }
    } on FileSystemException {
      // In use (the updater still running); the next start retries.
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
