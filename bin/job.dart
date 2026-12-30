// One download job, run as a child process by the server. It drives the
// source's engine (docs/engines.md) and post-processes every EPUB the engine
// produces; the server then moves each file into the library, where it alone
// knows which files already exist (lib/library/placement.dart).
//
// Protocol: lines on stdout starting with [eventPrefix] are JSON events for
// the server; every other line (including the engine's own log lines) is
// kept as job log.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/bundle.dart';
import 'package:lightnovel_epub_hub/config.dart';
import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/epub/postprocess.dart';
import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:lightnovel_epub_hub/jobs/job_protocol.dart';
import 'package:lightnovel_epub_hub/library/folder_names.dart';
import 'package:lightnovel_epub_hub/text/opencc.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:path/path.dart' as p;

Process? _engine;

/// Whether the job failed on this side rather than in the engine.
var _local = false;

Future<void> main(List<String> args) async {
  final JobSpec spec;
  try {
    spec = JobSpec.fromJson(
      jsonDecode(await File(args.single).readAsString())
          as Map<String, Object?>,
    );
  } catch (e) {
    stderr.writeln('usage: job <spec.json> ($e)');
    exit(64);
  }
  // The server's environment, which it checked at its start.
  openccBin = openccBinOf(Platform.environment, bundleRoot: windowsBundleRoot);
  // Cancelling kills this process; take the engine down with it. Windows
  // has no SIGTERM: the server ends the whole process tree there instead.
  if (!Platform.isWindows) {
    ProcessSignal.sigterm.watch().listen((_) {
      _engine?.kill();
      exit(143);
    });
  }
  try {
    await _run(spec);
    await stdout.flush();
    exit(0);
  } catch (e, st) {
    stderr.writeln('$e\n$st');
    _emit({
      'type': 'error',
      'message': errorText(e),
      // Passed on from the engine, so the server can tell a rate limit from
      // a site that stopped working.
      if (e is EngineException) 'code': ?e.code,
      // A failure on this side (post-processing, the disk, OpenCC) says
      // nothing about the site.
      if (_local || e is FileSystemException) 'local': true,
    });
    await stdout.flush();
    exit(1);
  }
}

void _emit(Map<String, Object?> event) =>
    stdout.writeln('$eventPrefix${jsonEncode(event)}');

/// The failure in an engine's plain `{"error": …}` line (docs/engines.md),
/// for an engine that fails without an `error` event.
EngineException? _errorLine(String line) {
  final text = line.trim();
  if (!text.startsWith('{')) return null;
  try {
    final json = jsonDecode(text);
    // An `error` event is told apart by its prefix, never by its shape.
    return json is Map<String, Object?> && json['error'] is String
        ? EngineException.fromJson(json)
        : null;
  } on FormatException {
    return null;
  }
}

Future<void> _run(JobSpec spec) async {
  final stage = Directory(p.join(spec.workDir, 'stage'))
    ..createSync(recursive: true);
  // An engine may keep a cache in its stage directory (wenku8 keeps fetched
  // chapters and images there), which lets a paused or restarted job go on
  // where it stopped. EPUBs of an earlier attempt go, so that none of them
  // is reported again.
  for (final f in stage.listSync(recursive: true).whereType<File>()) {
    if (f.path.endsWith('.epub')) f.deleteSync();
  }

  final engine = EngineClient(
    EngineManifest.fromJson(
      jsonDecode(File(p.join(spec.engineDir, 'engine.json')).readAsStringSync())
          as Map<String, Object?>,
    ),
    spec.engineDir,
    // The lookup below runs an engine process too; a cancel during it must
    // not leave that one behind.
    onStart: (process) => _engine = process,
  );
  final info = await engine.info(spec.bookId);
  final volumes = {for (final v in info.volumes) v.name: v};
  final missing = spec.volumes.where((n) => !volumes.containsKey(n)).toList();
  if (missing.isNotEmpty) throw StateError('找不到分卷：${missing.join('、')}');
  final folderTitle = spec.bookTitle ?? info.title;

  final engineSpec = File(p.join(spec.workDir, 'engine-spec.json'))
    ..writeAsStringSync(
      jsonEncode({
        'bookId': '${spec.bookId}',
        'volumes': spec.volumes,
        'merge': spec.merge,
        'outDir': stage.absolute.path,
      }),
    );
  final argv = engine.command('download', [engineSpec.absolute.path]);
  final process = await Process.start(
    argv.first,
    argv.skip(1).toList(),
    workingDirectory: stage.path,
    environment: engine.environment,
  );
  _engine = process;

  EngineException? engineError;
  EngineException? plainError;
  // The first failure on this side (an unreadable event, a file that cannot
  // be post-processed); it stops the engine, since the job fails anyway.
  (Object, StackTrace)? failure;
  void fail(Object e, StackTrace st) {
    if (failure != null) return;
    failure = (e, st);
    _local = true;
    stderr.writeln('$e\n$st');
    process.kill();
  }

  var outputs = 0;
  final produced = <String>{};
  final publishing = <Future<void>>[];
  void handle(Map<String, Object?> event) {
    switch (event['type']) {
      case 'total':
        _emit({
          'type': 'total',
          'chapters': event['chapters'],
          'bookTitle': folderTitle,
        });
      case 'label' || 'progress':
        _emit(event);
      case 'warning':
        stdout.writeln('warning: ${event['message'] ?? ''}');
        if (event['missingImages'] case final int n when n > 0) {
          _emit({'type': 'missingImages', 'count': n});
        }
      case 'output':
        outputs++;
        final names = (event['volumes'] as List).cast<String>();
        produced.addAll(names);
        publishing.add(
          _publish(
            spec,
            info,
            folderTitle,
            File(event['path'] as String),
            [
              for (final n in names)
                if (volumes[n] != null) volumes[n]!,
            ],
            File(p.join(spec.workDir, 'publish', '$outputs.epub')),
          ).catchError(fail),
        );
      case 'error':
        engineError = EngineException.fromJson(event);
    }
  }

  final stdoutDone = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((line) {
        if (!line.startsWith(engineEventPrefix)) {
          stdout.writeln(line);
          plainError = _errorLine(line) ?? plainError;
          return;
        }
        try {
          handle(
            jsonDecode(line.substring(engineEventPrefix.length))
                as Map<String, Object?>,
          );
        } catch (e, st) {
          fail(e, st);
        }
      });
  final stderrDone = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach(stderr.write);
  final results = await Future.wait<Object?>([
    process.exitCode,
    stdoutDone,
    stderrDone,
  ]);
  final code = results.first as int;
  await Future.wait(publishing);
  if (failure case (final e, final st)?) Error.throwWithStackTrace(e, st);
  if (code != 0) {
    throw engineError ?? plainError ?? EngineException('下載引擎異常結束（exit $code）');
  }
  if (outputs == 0) throw StateError('下載引擎沒有產生任何 EPUB 檔案');
  // A merged file names every volume in it, so this holds for both layouts.
  final absent = [
    for (final n in spec.volumes)
      if (!produced.contains(n)) n,
  ];
  if (absent.isNotEmpty) {
    throw StateError('下載引擎沒有產生這些分卷：${absent.join('、')}');
  }
}

Future<void> _publish(
  JobSpec spec,
  NovelInfo info,
  String folderTitle,
  File epub,
  List<VolumeInfo> volumes,
  File staged,
) async {
  final script = Script.of(traditional: spec.traditional);
  final path = await libraryPath(
    folderTitle,
    epubFileName(info.title, [for (final v in volumes) v.name]),
    script,
  );
  staged.parent.createSync(recursive: true);
  await postprocessEpub(
    epub.path,
    staged.path,
    script: script,
    // A merged file is the whole book rather than one volume of a series.
    series: volumes.length > 1 ? null : folderTitle,
  );
  final quality = analyzeEpub(await staged.readAsBytes());
  _emit({
    'type': 'file',
    'staged': staged.absolute.path,
    'path': path,
    'variant': script.variant,
    'merged': volumes.length > 1,
    'quality': quality.toJson(),
    'volumes': [
      for (final v in volumes)
        {'name': v.name, 'key': v.key, 'chapterCount': v.chapterCount},
    ],
  });
}
