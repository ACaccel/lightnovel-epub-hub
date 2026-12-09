// Engine `bilinovel`: bili_novel_packer behind the engine protocol
// (docs/engines.md). Upstream writes EPUBs relative to the cwd and prints to
// stdout, so downloads run inside a stage directory and only lines prefixed
// with [engineEventPrefix] are events.
import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/upstream/adapter.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  try {
    switch (args) {
      case ['info', final id]:
        final info = await UpstreamClient().fetchNovel(_bookId(id));
        stdout.writeln(jsonEncode(info.toJson()));
      case ['inspect', final specPath]:
        await _inspect(
          jsonDecode(await File(specPath).readAsString())
              as Map<String, Object?>,
        );
      case ['download', final specPath]:
        await _download(
          jsonDecode(await File(specPath).readAsString())
              as Map<String, Object?>,
        );
      case ['selftest']:
        // Compiling this binary already proves the adapter matches upstream;
        // the fixtures cover what the adapter parses itself.
        _selftest();
        stdout.writeln(jsonEncode({'ok': true}));
      default:
        stderr.writeln(
          'usage: engine_bilinovel info <id> | inspect <spec> | '
          'download <spec> | selftest',
        );
        exit(64);
    }
    await stdout.flush();
    exit(0);
  } catch (e, st) {
    stderr.writeln('$e\n$st');
    stdout.writeln(jsonEncode({'error': '$e'}));
    await stdout.flush();
    exit(1);
  }
}

int _bookId(String raw) =>
    int.tryParse(raw) ?? (throw FormatException('invalid book id: $raw'));

void _emit(Map<String, Object?> event) =>
    stdout.writeln('$engineEventPrefix${jsonEncode(event)}');

Future<void> _inspect(Map<String, Object?> spec) async {
  final names = [
    for (final n in spec['volumes'] as List? ?? const [])
      if (n is String) n,
  ];
  if (names.isEmpty) throw const FormatException('inspect spec has no volumes');
  final checkImages = (spec['checkImages'] as num?)?.toInt() ?? 1;
  await for (final result in UpstreamClient().inspect(
    _bookId('${spec['bookId']}'),
    names,
    checkImages: checkImages,
  )) {
    stdout.writeln(jsonEncode(result.toJson()));
    await stdout.flush();
  }
}

/// Engine directory holding `fixtures/`: set by the server for every engine
/// (and by the `engine` launcher), else derived from this script's location
/// in the repository.
String _engineDir() =>
    Platform.environment['ENGINE_DIR'] ??
    p.join(
      p.dirname(p.dirname(Platform.script.toFilePath())),
      'engines',
      'bilinovel',
    );

void _selftest() {
  String fixture(String name) =>
      File(p.join(_engineDir(), 'fixtures', name)).readAsStringSync();
  void check(bool ok, String what) {
    if (!ok) throw StateError('selftest: $what');
  }

  final pictures = parseBiliChapterPage(fixture('chapter_illustrations.html'));
  check(pictures.images.length == 15, 'illustration count');
  check(
    pictures.images.first == 'https://img3.readpai.com/1/1000/120141/72196.jpg',
    'image URL taken from data-src',
  );
  check(pictures.creditLines.isEmpty, 'no credit on a picture-only page');
  check(!pictures.hasNextPage, 'the next link names the next chapter');

  final credited = parseBiliChapterPage(fixture('chapter_credits.html'));
  check(
    credited.creditLines.length == 1 &&
        credited.creditLines.single == '台版 转自 轻之国度',
    'credit line: ${credited.creditLines}',
  );
  check(credited.images.length == 2, 'images next to credits');
  check(credited.hasNextPage, 'the chapter continues on a next page');
  check(credited.textChars > 300, 'text length ${credited.textChars}');
}

Future<void> _download(Map<String, Object?> spec) async {
  final bookId = _bookId('${spec['bookId']}');
  final names = (spec['volumes'] as List).cast<String>();
  final merge = spec['merge'] == true;
  final outDir = Directory(spec['outDir'] as String)
    ..createSync(recursive: true);
  Directory.current = outDir;

  final client = UpstreamClient();
  final info = await client.fetchNovel(bookId);
  final byName = {for (final v in info.volumes) v.name: v};
  _emit({
    'type': 'total',
    'chapters': names.fold<int>(
      0,
      (sum, n) => sum + (byName[n]?.chapterCount ?? 0),
    ),
  });

  var done = 0;
  final seen = <String>{};
  var produced = 0;
  await client.pack(
    bookId: bookId,
    volumeNames: names,
    merge: merge,
    onVolumeStart: (label) => _emit({'type': 'label', 'label': label}),
    progress: PackProgress(
      onChapter: (_) => _emit({'type': 'progress', 'done': ++done}),
    ),
    onOutputDone: (volumes) {
      final files = outDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.epub') && seen.add(f.path));
      for (final f in files) {
        produced++;
        _emit({
          'type': 'output',
          'path': p.absolute(f.path),
          'volumes': volumes,
        });
      }
    },
  );
  if (produced == 0) throw StateError('上游沒有產生任何 EPUB 檔案');
}
