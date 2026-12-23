import 'dart:io';

import 'package:path/path.dart' as p;

import 'bundle.dart';
import 'jobs/job_runner.dart';
import 'text/opencc.dart';
import 'update/app_update.dart';
import 'web/host_check.dart';
import 'web/reader_port.dart' as reader_port;

/// The configuration cannot be used; [errors] names every problem, so one
/// start reports them all.
class ConfigException implements Exception {
  final List<String> errors;
  const ConfigException(this.errors);

  @override
  String toString() => 'Invalid configuration:\n  ${errors.join('\n  ')}';
}

/// [name] in [env]; empty counts as unset, so a compose file can pass every
/// variable through whether or not the deployment sets it.
String? envValue(Map<String, String> env, String name) {
  final value = env[name];
  return value == null || value.isEmpty ? null : value;
}

/// The OpenCC tool [env] names; the Windows build carries its own copy and
/// elsewhere it is the one on the search path. The job process and the
/// smoke test read it here too, so they run the tool the server checked.
String openccBinOf(Map<String, String> env, {String? bundleRoot}) =>
    envValue(env, 'OPENCC_BIN') ??
    _under(bundleRoot, r'opencc\bin\opencc.exe') ??
    'opencc';

/// The engines directory [env] names.
String enginesDirOf(Map<String, String> env, {String? bundleRoot}) =>
    envValue(env, 'ENGINES_DIR') ?? _under(bundleRoot, 'engines') ?? 'engines';

/// The catalog snapshot [env] names, and whether the environment chose it:
/// the default file may be missing (the catalogs are then built from the
/// sites), a chosen one may not.
({String path, bool chosen}) catalogSeedOf(
  Map<String, String> env, {
  String? bundleRoot,
}) {
  final chosen = envValue(env, 'CATALOG_SEED');
  return (
    path:
        chosen ??
        _under(bundleRoot, r'seed\catalog.json.gz') ??
        'seed/catalog.json.gz',
    chosen: chosen != null,
  );
}

String? _under(String? root, String relative) =>
    root == null ? null : p.join(root, relative);

/// Everything the server reads from its environment, checked once at
/// startup.
class Config {
  final String dataDir;
  final String webDir;
  final String host;
  final int port;
  final JobCommand jobCommand;
  final String enginesDir;

  /// The OpenCC command line tool.
  final String openccBin;

  /// The catalog snapshot a new installation starts from.
  final String catalogSeed;
  final String upstreamVersion;
  final bool upstreamCheck;

  /// Version of the Windows build (its `VERSION` file); null elsewhere.
  final String? appVersion;

  /// Where the Windows build looks for its latest release.
  final Uri appUpdateFeed;

  /// The read-only port for reader apps on the local network; null (the
  /// default) leaves the catalog on the main port only.
  final int? readerPort;

  /// Password the read-only port asks for; null leaves it open.
  final String? readerPassword;

  /// How other devices reach the read-only port (`http://192.168.1.10:8446`),
  /// without a trailing slash. In a container the server cannot find this
  /// out, so the UI shows a complete catalog address only when it is given.
  final String? readerUrl;

  /// Names the main port answers to besides the loopback ones, in lower
  /// case (see `allowedHostsOnly`).
  final Set<String> allowedHosts;

  /// Largest import upload accepted, in bytes; null sets no limit. An
  /// import carries the whole library, so no fixed default fits every one.
  final int? importMaxBytes;

  const Config({
    required this.dataDir,
    required this.webDir,
    required this.host,
    required this.port,
    required this.jobCommand,
    required this.enginesDir,
    required this.openccBin,
    required this.catalogSeed,
    required this.upstreamVersion,
    required this.upstreamCheck,
    required this.appVersion,
    required this.appUpdateFeed,
    required this.readerPort,
    required this.readerPassword,
    required this.readerUrl,
    required this.allowedHosts,
    required this.importMaxBytes,
  });

  /// Reads the process environment; prints every problem and exits with 78
  /// (EX_CONFIG) when the configuration is invalid.
  factory Config.fromEnvironment() {
    try {
      return Config.read(
        Platform.environment,
        bundleRoot: windowsBundleRoot,
        warn: stderr.writeln,
      );
    } on ConfigException catch (e) {
      stderr.writeln(e);
      exit(78);
    }
  }

  /// Reads and checks every variable of [env]. Relative paths are resolved
  /// now, since the server changes its working directory later.
  ///
  /// [bundleRoot] is the Windows build's folder (see `windowsBundleRoot`),
  /// which supplies the defaults there. [warn] is told about settings that
  /// are ignored rather than wrong. [checkOpencc] returns why the OpenCC
  /// tool cannot be used, or null. Throws a [ConfigException] listing every
  /// problem.
  factory Config.read(
    Map<String, String> env, {
    String? bundleRoot,
    void Function(String message)? warn,
    String? Function(String bin) checkOpencc = openccProblem,
  }) {
    final errors = <String>[];
    String? set(String name) => envValue(env, name);
    String? inBundle(String relative) => _under(bundleRoot, relative);
    // The Windows build runs from its folder with no environment set; it
    // serves this computer only and has no engine updates to announce, since
    // its users cannot run scripts/update.sh.
    final bundled = bundleRoot != null;

    final port = int.tryParse(set('PORT') ?? '8445');
    if (port == null || port < 1 || port > 65535) errors.add('PORT is invalid');
    final host = bundled ? '127.0.0.1' : set('HOST') ?? '127.0.0.1';
    if (!_isAddressOrName(host)) {
      errors.add('HOST $host is not an address or a host name');
    }
    if (bundled) {
      final ignored = [
        for (final name in const [
          'HOST',
          'OPDS_PORT',
          'OPDS_PASSWORD',
          'OPDS_URL',
          'UPSTREAM_CHECK',
        ])
          if (set(name) != null) name,
      ];
      if (ignored.isNotEmpty) {
        warn?.call(
          'Ignored in the Windows build, which serves this computer only: '
          '${ignored.join(', ')}',
        );
      }
    }

    final readerPortText = bundled ? null : set('OPDS_PORT');
    final readerPort = readerPortText == null
        ? null
        : int.tryParse(readerPortText);
    final readerPassword = bundled ? null : set('OPDS_PASSWORD');
    if (readerPortText != null &&
        (readerPort == null ||
            readerPort < 1 ||
            readerPort > 65535 ||
            readerPort == port)) {
      errors.add('OPDS_PORT is invalid or the same as PORT');
    }
    final readerUrlText = bundled ? null : set('OPDS_URL');
    final readerUri = readerUrlText == null
        ? null
        : Uri.tryParse(readerUrlText);
    if (readerUrlText != null) {
      if (readerPortText == null) errors.add('OPDS_URL needs OPDS_PORT');
      // The catalog paths are appended to it, so it names a server only.
      if (readerUri == null ||
          !readerUri.isScheme('http') && !readerUri.isScheme('https') ||
          readerUri.host.isEmpty ||
          readerUri.userInfo.isNotEmpty ||
          (readerUri.path.isNotEmpty && readerUri.path != '/') ||
          readerUri.hasQuery ||
          readerUri.hasFragment) {
        errors.add('OPDS_URL is not an http(s) address without a path');
      }
    }
    if (readerPassword != null) {
      // Without the port the password would protect nothing, which is more
      // likely a mistake than an intention.
      if (readerPortText == null) errors.add('OPDS_PASSWORD needs OPDS_PORT');
      if (readerPassword.length < reader_port.minReaderPasswordLength) {
        errors.add(
          'OPDS_PASSWORD is shorter than '
          '${reader_port.minReaderPasswordLength} characters',
        );
      }
    }

    var allowedHosts = const <String>{};
    try {
      allowedHosts = parseAllowedHosts(set('ALLOWED_HOSTS') ?? '');
    } on FormatException catch (e) {
      errors.add('ALLOWED_HOSTS: ${e.message}');
    }
    final importMaxText = set('IMPORT_MAX_BYTES');
    final importMaxBytes = importMaxText == null
        ? null
        : int.tryParse(importMaxText);
    if (importMaxText != null &&
        (importMaxBytes == null || importMaxBytes < 1)) {
      errors.add('IMPORT_MAX_BYTES is not a positive number of bytes');
    }

    final dataDir = set('DATA_DIR') ?? inBundle('data') ?? 'data';
    if (_dataDirProblem(dataDir) case final problem?) {
      errors.add('DATA_DIR $dataDir $problem');
    }
    final webDir = set('WEB_DIR') ?? inBundle('web') ?? 'web';
    if (!Directory(webDir).existsSync()) errors.add('WEB_DIR $webDir missing');
    final jobBin = set('JOB_BIN') ?? inBundle(r'bin\job.exe');
    final jobCommand = jobBin == null
        ? JobCommand(Platform.resolvedExecutable, [
            'run',
            p.absolute('bin/job.dart'),
          ])
        : JobCommand(p.absolute(jobBin));
    if (jobBin != null && !File(jobBin).existsSync()) {
      errors.add('JOB_BIN $jobBin missing');
    }
    final enginesDir = enginesDirOf(env, bundleRoot: bundleRoot);
    if (!Directory(enginesDir).existsSync()) {
      errors.add('ENGINES_DIR $enginesDir missing');
    }
    final openccBin = openccBinOf(env, bundleRoot: bundleRoot);
    if (p.basename(openccBin) != openccBin && !p.isAbsolute(openccBin)) {
      // The server works from its log folder and the job processes read the
      // same variable, so a relative path would name a different file there.
      errors.add(
        'OPENCC_BIN $openccBin must be a command name or an absolute path',
      );
    } else if (checkOpencc(openccBin) case final problem?) {
      errors.add('OPENCC_BIN $openccBin cannot run: $problem');
    }
    final seed = catalogSeedOf(env, bundleRoot: bundleRoot);
    if (seed.chosen && !File(seed.path).existsSync()) {
      errors.add('CATALOG_SEED ${seed.path} missing');
    }

    final chosenVersionFile = set('UPSTREAM_VERSION_FILE');
    final versionFile = chosenVersionFile ?? inBundle('UPSTREAM_VERSION');
    final hasVersionFile =
        versionFile != null && File(versionFile).existsSync();
    if (chosenVersionFile != null && !hasVersionFile) {
      errors.add('UPSTREAM_VERSION_FILE $chosenVersionFile missing');
    }
    final upstreamVersion =
        set('UPSTREAM_VERSION') ??
        (hasVersionFile ? File(versionFile).readAsStringSync().trim() : null) ??
        'unknown';
    final upstreamCheckText = set('UPSTREAM_CHECK');
    if (upstreamCheckText != null &&
        upstreamCheckText != '0' &&
        upstreamCheckText != '1') {
      errors.add('UPSTREAM_CHECK is neither 0 nor 1');
    }

    final appVersionFile = inBundle('VERSION');
    String? appVersion;
    if (appVersionFile != null) {
      if (File(appVersionFile).existsSync()) {
        appVersion = File(appVersionFile).readAsStringSync().trim();
      } else {
        // A development version never looks for updates by itself.
        appVersion = '0.0.0';
        warn?.call(
          '$appVersionFile is missing: running as version 0.0.0, which does '
          'not check for updates automatically',
        );
      }
    }
    // Tests of the update point this at a local copy of the release feed.
    final feed = Uri.tryParse(set('APP_UPDATE_URL') ?? '$defaultReleaseFeed');
    if (feed == null || !feed.isScheme('https') && !feed.isScheme('http')) {
      errors.add('APP_UPDATE_URL is not an http(s) URL');
    }

    if (errors.isNotEmpty) throw ConfigException(errors);
    return Config(
      dataDir: p.absolute(dataDir),
      webDir: p.absolute(webDir),
      host: host,
      port: port!,
      jobCommand: jobCommand,
      enginesDir: p.absolute(enginesDir),
      openccBin: openccBin,
      catalogSeed: p.absolute(seed.path),
      upstreamVersion: upstreamVersion,
      upstreamCheck: !bundled && upstreamCheckText != '0',
      appVersion: appVersion,
      appUpdateFeed: feed!,
      readerPort: readerPort,
      readerPassword: readerPassword,
      readerUrl: readerUri?.origin,
      allowedHosts: allowedHosts,
      importMaxBytes: importMaxBytes,
    );
  }
}

final _hostName = RegExp(
  r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
  r'(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$',
);

/// Whether [host] can be listened on: an IP address, or a name to look up.
/// Digits and dots alone must be an address, not a mistyped one.
bool _isAddressOrName(String host) =>
    InternetAddress.tryParse(host) != null ||
    (_hostName.hasMatch(host) && !RegExp(r'^[\d.]+$').hasMatch(host));

/// Why [dir] cannot hold the service's data, or null when it can: it is
/// created when missing and must take new files.
String? _dataDirProblem(String dir) {
  try {
    final directory = Directory(dir)..createSync(recursive: true);
    directory.createTempSync('.write-check-').deleteSync();
    return null;
  } on FileSystemException catch (e) {
    return 'cannot be written: ${e.osError?.message ?? e.message}';
  }
}
