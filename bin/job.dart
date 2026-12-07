// One download job, run as a child process by the server so that upstream's
// cwd-relative output, global logger and stdout printing stay isolated.
//
// Protocol: lines on stdout starting with [eventPrefix] are JSON events for
// the server; every other line is upstream console output kept as job log.
import 'dart:convert';
import 'dart:io';

import 'package:bili_novel_server/epub/postprocess.dart';
import 'package:bili_novel_server/epub/quality.dart';
import 'package:bili_novel_server/jobs/job_protocol.dart';
import 'package:bili_novel_server/library/folder_names.dart';
import 'package:bili_novel_server/upstream/adapter.dart';
import 'package:path/path.dart' as p;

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
  // Upstream writes EPUBs and its log file relative to the cwd.
  Directory.current = stage;

  final client = UpstreamClient();
  final info = await client.fetchNovel(spec.bookId);
  final volumes = {for (final v in info.volumes) v.name: v};
  final total = spec.volumes.fold<int>(
    0,
    (sum, name) => sum + (volumes[name]?.chapterCount ?? 0),
  );
  _emit({'type': 'total', 'chapters': total, 'bookTitle': info.title});

  var done = 0;
  final seen = <String>{};
  final pending = <Future<void>>[];

  await client.pack(
    bookId: spec.bookId,
    volumeNames: spec.volumes,
    merge: spec.merge,
    onVolumeStart: (name) => _emit({'type': 'label', 'label': name}),
    progress: PackProgress(
      onChapter: (_) => _emit({'type': 'progress', 'done': ++done}),
    ),
    onOutputDone: (names) {
      final produced = stage
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.epub') && seen.add(f.path))
          .toList();
      for (final file in produced) {
        pending.add(
          _publish(spec, info, file, [
            for (final n in names)
              if (volumes[n] != null) volumes[n]!,
          ]),
        );
      }
    },
  );
  await Future.wait(pending);
  if (seen.isEmpty) throw StateError('上游沒有產生任何 EPUB 檔案');
}

Future<void> _publish(
  JobSpec spec,
  NovelInfo info,
  File epub,
  List<VolumeInfo> volumes,
) async {
  final folder = await libraryFolderName(info.title);
  final name = await libraryFileName(
    p.basename(epub.path),
    traditional: spec.traditional,
  );
  final relative = p.join(folder, name);
  final target = File(p.join(spec.libraryDir, relative));
  target.parent.createSync(recursive: true);
  final temp = File('${target.path}.part');
  final result = await postprocessEpub(
    epub.path,
    temp.path,
    toTraditional: spec.traditional,
    // A merged file is the whole book rather than one volume of a series.
    series: volumes.length > 1 ? null : info.title,
  );
  temp.renameSync(target.path);
  final quality = analyzeEpub(await target.readAsBytes());
  _emit({
    'type': 'file',
    'path': relative,
    'size': target.lengthSync(),
    'variant': spec.traditional ? 'tw' : 'original',
    'language': result.language,
    'merged': volumes.length > 1,
    'quality': quality.toJson(),
    'volumes': [
      for (final v in volumes)
        {'name': v.name, 'key': v.key, 'chapterCount': v.chapterCount},
    ],
  });
}
