import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'protocol.dart';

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

class EngineException implements Exception {
  final String message;
  const EngineException(this.message);

  @override
  String toString() => message;
}

/// Runs one engine's commands as subprocesses.
class EngineClient {
  final EngineManifest manifest;

  /// Directory that `{dir}` in the manifest command expands to.
  final String dir;
  final Duration infoTimeout;

  EngineClient(
    this.manifest,
    this.dir, {
    this.infoTimeout = const Duration(minutes: 2),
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
    final argv = command('probe', ['$from', '$to']);
    final process = await Process.start(
      argv.first,
      argv.skip(1).toList(),
      environment: environment,
    );
    final stderrText = process.stderr.transform(utf8.decoder).join();
    String? error;
    await for (final line
        in process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final json = _tryJson(line);
      if (json == null) continue;
      if (json.containsKey('id')) {
        yield ProbeEntry.fromJson(json);
      } else if (json['error'] is String) {
        error = json['error'] as String;
      }
    }
    final code = await process.exitCode;
    if (code != 0) {
      throw EngineException(
        error ?? _lastLine(await stderrText) ?? 'probe exited with $code',
      );
    }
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
    Process? process;
    var exited = false;
    try {
      final spec = File(p.join(tmp.path, 'spec.json'))
        ..writeAsStringSync(
          jsonEncode({
            'bookId': '$bookId',
            'volumes': volumes,
            'checkImages': checkImages,
          }),
        );
      final argv = command('inspect', [spec.path]);
      try {
        // Engines may write logs to their cwd (upstream bili_novel_packer
        // does), so keep that out of the server's directory.
        process = await Process.start(
          argv.first,
          argv.skip(1).toList(),
          workingDirectory: tmp.path,
          environment: environment,
        );
      } on ProcessException catch (e) {
        throw EngineException('cannot start ${manifest.id}: ${e.message}');
      }
      final stderrText = process.stderr.transform(utf8.decoder).join();
      String? error;
      await for (final line
          in process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        final json = _tryJson(line);
        if (json == null) continue;
        if (json['volume'] is String) {
          yield VolumeInspection.fromJson(json);
        } else if (json['error'] is String) {
          error = json['error'] as String;
        }
      }
      final code = await process.exitCode;
      exited = true;
      if (code != 0) {
        throw EngineException(
          error ?? _lastLine(await stderrText) ?? 'inspect exited with $code',
        );
      }
    } finally {
      // A listener that stops early must not leave the engine running.
      if (!exited) process?.kill();
      tmp.deleteSync(recursive: true);
    }
  }

  Future<Map<String, Object?>> _runJson(
    String subcommand,
    List<String> args,
  ) async {
    final argv = command(subcommand, args);
    final ProcessResult result;
    try {
      result = await Process.run(
        argv.first,
        argv.skip(1).toList(),
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
        environment: environment,
      ).timeout(infoTimeout);
    } on TimeoutException {
      throw EngineException('${manifest.id} $subcommand timed out');
    } on ProcessException catch (e) {
      throw EngineException('cannot start ${manifest.id}: ${e.message}');
    }
    final lines = (result.stdout as String)
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final last = lines.isEmpty ? null : _tryJson(lines.last);
    if (result.exitCode != 0 || last == null || last['error'] is String) {
      throw EngineException(
        (last?['error'] as String?) ??
            _lastLine(result.stderr as String) ??
            '${manifest.id} $subcommand exited with ${result.exitCode}',
      );
    }
    return last;
  }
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

  /// For tests.
  factory EngineRegistry.of(List<EngineClient> engines) => EngineRegistry._(
    {for (final e in engines) e.manifest.id: e},
    {
      for (final e in engines.reversed)
        for (final s in e.manifest.sources) s: e,
    },
  );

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
