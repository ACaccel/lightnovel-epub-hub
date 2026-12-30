import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'protocol.dart';

export 'protocol.dart' show EngineException;

/// Parsed `engines/<id>/engine.json` (see docs/engines.md).
class EngineManifest {
  final String id;
  final String name;
  final List<String> sources;
  final String upstreamRepo;
  final String upstreamRef;
  final String license;
  final String runtime;
  final List<String> command;

  /// The command on Windows, where launchers and interpreter paths differ;
  /// null when [command] works there too.
  final List<String>? windowsCommand;
  final Set<String> capabilities;

  const EngineManifest({
    required this.id,
    required this.name,
    required this.sources,
    required this.upstreamRepo,
    required this.upstreamRef,
    required this.license,
    required this.runtime,
    required this.command,
    this.windowsCommand,
    required this.capabilities,
  });

  factory EngineManifest.fromJson(Map<String, Object?> json) {
    final upstream = json['upstream'] as Map<String, Object?>? ?? const {};
    final manifest = EngineManifest(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sources: (json['sources'] as List? ?? const []).cast<String>(),
      upstreamRepo: upstream['repo'] as String? ?? '',
      upstreamRef: upstream['ref'] as String? ?? '',
      license: upstream['license'] as String? ?? '',
      runtime: json['runtime'] as String? ?? '',
      command: (json['command'] as List? ?? const []).cast<String>(),
      windowsCommand: (json['command_windows'] as List?)?.cast<String>(),
      capabilities: (json['capabilities'] as List? ?? const [])
          .cast<String>()
          .toSet(),
    );
    final problems = [
      if (manifest.id.isEmpty) 'id',
      if (manifest.sources.isEmpty) 'sources',
      if (manifest.command.isEmpty) 'command',
      if (manifest.windowsCommand?.isEmpty ?? false) 'command_windows',
      if (!manifest.capabilities.containsAll(const {'info', 'download'}))
        'capabilities (info and download are required)',
    ];
    if (problems.isNotEmpty) {
      throw FormatException(
        'engine manifest is missing ${problems.join(', ')}',
      );
    }
    return manifest;
  }
}

/// Runs one engine's commands as subprocesses.
class EngineClient {
  final EngineManifest manifest;

  /// Directory that `{dir}` in the manifest command expands to.
  final String dir;
  final Duration infoTimeout;

  /// How long a `probe` or `inspect` may print nothing, on stdout or stderr,
  /// before it counts as hung and is ended. An engine waiting out a rate
  /// limit stays silent for up to about three minutes (the wenku8 fetcher's
  /// longest wait), so this is well beyond a working engine.
  final Duration idleTimeout;

  /// Told of every engine process as it starts, so the caller can end the
  /// one that is running when it is stopped itself.
  final void Function(Process process)? onStart;

  EngineClient(
    this.manifest,
    this.dir, {
    this.infoTimeout = const Duration(minutes: 2),
    this.idleTimeout = const Duration(minutes: 10),
    this.onStart,
    bool? windows,
  }) : windows = windows ?? Platform.isWindows;

  /// The argv to run [subcommand] with [args].
  List<String> command(String subcommand, [List<String> args = const []]) => [
    for (final part
        in (windows ? manifest.windowsCommand : null) ?? manifest.command)
      part.replaceAll('{dir}', dir),
    subcommand,
    ...args,
  ];

  /// Whether to use the manifest's Windows command; a parameter so tests on
  /// any host can check both.
  final bool windows;

  /// Added to the engine's environment: its own directory (for fixtures and
  /// other files beside it), and UTF-8 for Python, which would otherwise use
  /// the Windows code page (cp950 on zh-TW) for stdout and file names.
  Map<String, String> get environment => {
    'ENGINE_DIR': dir,
    'PYTHONUTF8': '1',
    'PYTHONIOENCODING': 'utf-8',
  };

  bool supports(String capability) =>
      manifest.capabilities.contains(capability);

  Future<NovelInfo> info(int bookId) async {
    final json = await _runJson('info', ['$bookId']);
    return NovelInfo.fromJson(json);
  }

  /// Streams one entry per id in [from]..[to]; the engine paces requests.
  Stream<ProbeEntry> probe(int from, int to) async* {
    if (!supports('probe')) {
      throw EngineException('${manifest.id} does not support probe');
    }
    yield* _stream('probe', [
      '$from',
      '$to',
    ], isEntry: (json) => json.containsKey('id')).map(ProbeEntry.fromJson);
  }

  /// Streams one inspection per requested volume, in order; the engine
  /// paces requests and reads the catalog once per call.
  Stream<VolumeInspection> inspect(
    int bookId,
    List<String> volumes, {
    int checkImages = 1,
  }) async* {
    if (!supports('inspect')) {
      throw EngineException('${manifest.id} does not support inspect');
    }
    final tmp = Directory.systemTemp.createTempSync('inspect');
    try {
      final spec = File(p.join(tmp.path, 'spec.json'))
        ..writeAsStringSync(
          jsonEncode({
            'bookId': '$bookId',
            'volumes': volumes,
            'checkImages': checkImages,
          }),
        );
      // Engines may write logs to their cwd (upstream bili_novel_packer
      // does), so keep that out of the server's directory.
      yield* _stream(
        'inspect',
        [spec.path],
        isEntry: (json) => json['volume'] is String,
        workingDirectory: tmp.path,
      ).map(VolumeInspection.fromJson);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }

  /// Runs [subcommand] and streams its JSON stdout lines that [isEntry]
  /// accepts; other lines are logs, except an `{"error": …}` line, which
  /// becomes the error when the engine fails. An engine silent for
  /// [idleTimeout] is ended and reported as failed: nothing else would end
  /// a hung one, and its source would never be probed again.
  Stream<Map<String, Object?>> _stream(
    String subcommand,
    List<String> args, {
    required bool Function(Map<String, Object?> json) isEntry,
    String? workingDirectory,
  }) async* {
    final process = await _start(subcommand, args, workingDirectory);
    var exited = false;
    var stalled = false;
    Timer? idle;
    void alive() {
      idle?.cancel();
      idle = Timer(idleTimeout, () {
        stalled = true;
        process.kill();
      });
    }

    try {
      alive();
      final stderrText = process.stderr.transform(_decoder).map((chunk) {
        alive();
        return chunk;
      }).join();
      EngineException? error;
      await for (final line
          in process.stdout
              .transform(_decoder)
              .transform(const LineSplitter())) {
        alive();
        final json = _tryJson(line);
        if (json == null) continue;
        if (isEntry(json)) {
          // The time the listener takes is not the engine's silence.
          idle?.cancel();
          yield json;
          alive();
        } else {
          error = EngineException.fromJson(json) ?? error;
        }
      }
      final code = await process.exitCode;
      exited = true;
      if (stalled) {
        throw EngineException(
          '${manifest.id} $subcommand printed nothing for '
          '${idleTimeout.inSeconds} s and was ended',
        );
      }
      if (code != 0) {
        throw error ??
            EngineException(
              _lastLine(await stderrText) ?? '$subcommand exited with $code',
            );
      }
    } finally {
      idle?.cancel();
      // A listener that stops early must not leave the engine running.
      if (!exited) process.kill();
    }
  }

  Future<Map<String, Object?>> _runJson(
    String subcommand,
    List<String> args,
  ) async {
    final process = await _start(subcommand, args, null);
    final stdoutText = process.stdout.transform(_decoder).join();
    final stderrText = process.stderr.transform(_decoder).join();
    final int code;
    try {
      code = await process.exitCode.timeout(infoTimeout);
    } on TimeoutException {
      // An engine waiting out a rate limit would otherwise sleep on, and
      // keep the limit going with its retries.
      process.kill();
      throw EngineException('${manifest.id} $subcommand timed out');
    }
    final lines = (await stdoutText)
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final last = lines.isEmpty ? null : _tryJson(lines.last);
    final error = last == null ? null : EngineException.fromJson(last);
    if (code != 0 || last == null || error != null) {
      throw error ??
          EngineException(
            _lastLine(await stderrText) ??
                '${manifest.id} $subcommand exited with $code',
          );
    }
    return last;
  }

  Future<Process> _start(
    String subcommand,
    List<String> args,
    String? workingDirectory,
  ) async {
    final argv = command(subcommand, args);
    try {
      final process = await Process.start(
        argv.first,
        argv.skip(1).toList(),
        workingDirectory: workingDirectory,
        environment: environment,
      );
      onStart?.call(process);
      return process;
    } on ProcessException catch (e) {
      throw EngineException('cannot start ${manifest.id}: ${e.message}');
    }
  }

  // Malformed output must not fail the call before its exit code is read.
  static const _decoder = Utf8Decoder(allowMalformed: true);
}

/// All engines found under one directory, indexed by the sources they serve.
class EngineRegistry {
  final Map<String, EngineClient> _byId;
  final Map<String, EngineClient> _bySource;

  EngineRegistry._(this._byId, this._bySource);

  /// Loads every `<dir>/<id>/engine.json`; the first engine (by id order)
  /// listed for a source serves it.
  factory EngineRegistry.load(String enginesDir) {
    final byId = <String, EngineClient>{};
    final bySource = <String, EngineClient>{};
    final root = Directory(enginesDir);
    if (!root.existsSync()) {
      throw FileSystemException('engines directory not found', enginesDir);
    }
    final dirs = root.listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final d in dirs) {
      final file = File(p.join(d.path, 'engine.json'));
      if (!file.existsSync()) continue;
      final manifest = EngineManifest.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
      );
      final client = EngineClient(manifest, d.absolute.path);
      byId[manifest.id] = client;
      for (final s in manifest.sources) {
        bySource.putIfAbsent(s, () => client);
      }
    }
    return EngineRegistry._(byId, bySource);
  }

  Iterable<EngineClient> get engines => _byId.values;

  Set<String> get sources => _bySource.keys.toSet();

  EngineClient? forSource(String source) => _bySource[source];

  EngineClient require(String source) =>
      _bySource[source] ??
      (throw EngineException('no engine serves source "$source"'));
}

Map<String, Object?>? _tryJson(String line) {
  final text = line.trim();
  if (!text.startsWith('{')) return null;
  try {
    final v = jsonDecode(text);
    return v is Map<String, Object?> ? v : null;
  } on FormatException {
    return null;
  }
}

String? _lastLine(String text) {
  final lines = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty);
  return lines.isEmpty ? null : lines.last;
}
