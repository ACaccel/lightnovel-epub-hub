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

import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/epub/postprocess.dart';
import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:lightnovel_epub_hub/jobs/job_protocol.dart';
import 'package:lightnovel_epub_hub/library/folder_names.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:path/path.dart' as p;

Process? _engine;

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
    _emit({'type': 'done'});
    exit(0);
  } catch (e, st) {
    stderr.writeln('$e\n$st');
    _emit({'type': 'error', 'message': '$e'});
    exit(1);
  }
}

void _emit(Map<String, Object?> event) =>
    stdout.writeln('$eventPrefix${jsonEncode(event)}');

Future<void> _run(JobSpec spec) async {
  final stage = Directory(p.join(spec.workDir, 'stage'));
  if (stage.existsSync()) stage.deleteSync(recursive: true);
  stage.createSync(recursive: true);

  final engine = EngineClient(
    EngineManifest.fromJson(
      jsonDecode(File(p.join(spec.engineDir, 'engine.json')).readAsStringSync())
          as Map<String, Object?>,
    ),
    spec.engineDir,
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

  String? engineError;
  var outputs = 0;
  final publishing = <Future<void>>[];
  final stdoutDone = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .forEach((line) {
        if (!line.startsWith(engineEventPrefix)) {
          stdout.writeln(line);
          return;
        }
        final event =
            jsonDecode(line.substring(engineEventPrefix.length))
                as Map<String, Object?>;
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
            publishing.add(
              _publish(spec, info, folderTitle, File(event['path'] as String), [
                for (final n in names)
                  if (volumes[n] != null) volumes[n]!,
              ], File(p.join(spec.workDir, 'publish', '$outputs.epub'))),
            );
          case 'error':
            engineError = event['message'] as String?;
        }
      });
  final stderrDone = process.stderr
      .transform(utf8.decoder)
      .forEach(stderr.write);
  final code = await process.exitCode;
  await Future.wait([stdoutDone, stderrDone]);
  await Future.wait(publishing);
  if (code != 0) {
    throw StateError(engineError ?? '下載引擎異常結束（exit $code）');
  }
  if (outputs == 0) throw StateError('下載引擎沒有產生任何 EPUB 檔案');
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
  final result = await postprocessEpub(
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
    'language': result.language,
    'merged': volumes.length > 1,
    'quality': quality.toJson(),
    'volumes': [
      for (final v in volumes)
        {'name': v.name, 'key': v.key, 'chapterCount': v.chapterCount},
    ],
  });
}
