// The job process (bin/job.dart) against a stand-in engine: how it relays
// engine events and errors to the server.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/jobs/job_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// Engine stand-in. `info` lists volumes v1 and v2; `download` does what the
/// `mode` file in its directory names and reports EPUBs it copies from
/// `book.epub` (a valid one) or `broken.epub` beside it.
const _engine = r'''
import 'dart:convert';
import 'dart:io';

void out(String line) => stdout.add(utf8.encode('$line\n'));
void event(Map<String, Object?> e) => out('@@ENGINE ${jsonEncode(e)}');

Future<void> main(List<String> args) async {
  final dir = Platform.environment['ENGINE_DIR']!;
  if (args.first == 'info') {
    out(jsonEncode({
      'id': args[1], 'title': '书', 'volumes': [
        {'name': 'v1', 'chapterCount': 2, 'key': 'k1'},
        {'name': 'v2', 'chapterCount': 3, 'key': 'k2'},
      ],
    }));
    return;
  }
  final spec = jsonDecode(File(args[1]).readAsStringSync()) as Map;
  final outDir = spec['outDir'] as String;
  String copy(String from, String name) =>
      File('$dir/$from').copySync('$outDir/$name').path;
  switch (File('$dir/mode').readAsStringSync().trim()) {
    case 'ok':
      event({'type': 'total', 'chapters': 5});
      event({'type': 'label', 'label': 'v1'});
      event({'type': 'progress', 'done': 1});
      out('fetching v1');
      event({'type': 'warning', 'message': '2 張插圖下載失敗', 'missingImages': 2});
      event({'type': 'output', 'path': copy('book.epub', 'a.epub'), 'volumes': ['v1']});
      event({'type': 'output', 'path': copy('book.epub', 'b.epub'), 'volumes': ['v2']});
    case 'event-error':
      event({'type': 'error', 'message': '限制請求頻率', 'code': 'rate_limited'});
      out(jsonEncode({'error': '限制請求頻率', 'code': 'rate_limited'}));
      exitCode = 1;
    case 'plain-error':
      out('Traceback ...');
      out(jsonEncode({'error': '請稍後再試', 'code': 'rate_limited'}));
      exitCode = 1;
    case 'uncoded-error':
      event({'type': 'error', 'message': '找不到這本書'});
      out(jsonEncode({'error': '找不到這本書'}));
      exitCode = 1;
    case 'broken':
      event({'type': 'output', 'path': copy('broken.epub', 'a.epub'), 'volumes': ['v1']});
      // A job that failed must not wait for the rest of the download.
      await Future<void>.delayed(const Duration(minutes: 1));
    case 'short':
      event({'type': 'output', 'path': copy('book.epub', 'a.epub'), 'volumes': ['v1']});
  }
}
''';

List<int> _epub() {
  const xhtml =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>书</title>'
      '</head><body><p>这是一个故事。</p></body></html>';
  final files = {
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml':
        '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
        '<rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
    'OEBPS/content.opf':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'unique-identifier="id" version="3.0"><metadata>'
        '<dc:identifier id="id">uuid-1</dc:identifier>'
        '<dc:language>zh-CN</dc:language><dc:title>书</dc:title>'
        '</metadata><manifest><item id="c1" href="c1.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
    'OEBPS/c1.xhtml': xhtml,
  };
  final archive = Archive();
  files.forEach((name, text) {
    archive.add(
      ArchiveFile.bytes(name, utf8.encode(text))
        ..compression = name == 'mimetype'
            ? CompressionType.none
            : CompressionType.deflate,
    );
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late List<String> engine;
  late String jobDill;
  late Directory tmp;

  setUpAll(() async {
    engine = await dartProgram(_engine);
    final dir = Directory.systemTemp.createTempSync('job_test_bin');
    addTearDown(() => dir.deleteSync(recursive: true));
    jobDill = p.join(dir.path, 'job.dill');
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'kernel',
      '--verbosity=error',
      'bin/job.dart',
      '-o',
      jobDill,
    ]);
    if (result.exitCode != 0) {
      throw StateError('cannot compile bin/job.dart: ${result.stderr}');
    }
  });

  setUp(() => tmp = Directory.systemTemp.createTempSync('job_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Runs one job in [mode]; returns its exit code, events and log lines.
  Future<(int, List<Map<String, Object?>>, List<String>)> runJob(
    String mode, {
    List<String> volumes = const ['v1', 'v2'],
  }) async {
    final engineDir = Directory(p.join(tmp.path, 'engine'))..createSync();
    File(p.join(engineDir.path, 'engine.json')).writeAsStringSync(
      jsonEncode({
        'id': 'fake',
        'sources': ['fake'],
        'command': engine,
        'capabilities': ['info', 'download'],
      }),
    );
    File(p.join(engineDir.path, 'mode')).writeAsStringSync(mode);
    File(p.join(engineDir.path, 'book.epub')).writeAsBytesSync(_epub());
    File(p.join(engineDir.path, 'broken.epub')).writeAsStringSync('<html>');
    final work = Directory(p.join(tmp.path, 'work'))..createSync();
    final spec = File(p.join(work.path, 'spec.json'))
      ..writeAsStringSync(
        jsonEncode(
          JobSpec(
            source: 'fake',
            bookId: 1,
            bookTitle: null,
            volumes: volumes,
            merge: false,
            traditional: true,
            engineDir: engineDir.path,
            workDir: work.path,
          ).toJson(),
        ),
      );
    // The job writes UTF-8 like the server reads it; the default decoder
    // would use the Windows code page.
    final result = await Process.run(
      Platform.resolvedExecutable,
      [jobDill, spec.path],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 30));
    final events = <Map<String, Object?>>[];
    final log = <String>[];
    for (final line in const LineSplitter().convert(result.stdout as String)) {
      if (line.startsWith(eventPrefix)) {
        events.add(
          jsonDecode(line.substring(eventPrefix.length))
              as Map<String, Object?>,
        );
      } else {
        log.add(line);
      }
    }
    return (result.exitCode, events, log);
  }

  String? errorOf(List<Map<String, Object?>> events) =>
      events.lastWhere((e) => e['type'] == 'error')['message'] as String?;

  test('translates engine events and publishes every output', () async {
    // Left by an earlier attempt: the cache stays, its EPUB goes.
    final stage = Directory(p.join(tmp.path, 'work', 'stage', 'out', 'cache'))
      ..createSync(recursive: true);
    final cached = File(p.join(stage.path, '1.html'))..writeAsStringSync('x');
    final stale = File(p.join(tmp.path, 'work', 'stage', 'old.epub'))
      ..writeAsStringSync('x');

    final (code, events, log) = await runJob('ok');
    expect(code, 0, reason: '$events $log');
    expect(cached.existsSync(), isTrue);
    expect(stale.existsSync(), isFalse);
    expect(log, containsAll(['fetching v1', 'warning: 2 張插圖下載失敗']));
    expect(events.first, {'type': 'total', 'chapters': 5, 'bookTitle': '书'});
    expect(events, contains(equals({'type': 'label', 'label': 'v1'})));
    expect(events, contains(equals({'type': 'progress', 'done': 1})));
    expect(events, contains(equals({'type': 'missingImages', 'count': 2})));
    final files = events.where((e) => e['type'] == 'file').toList();
    expect(files, hasLength(2));
    final first = files.firstWhere(
      (f) => (f['volumes'] as List).single['name'] == 'v1',
    );
    expect(first['variant'], 'tw');
    expect(first['merged'], isFalse);
    expect(first['volumes'], [
      {'name': 'v1', 'key': 'k1', 'chapterCount': 2},
    ]);
    expect(File(first['staged'] as String).existsSync(), isTrue);
  });

  test('relays the engine error event with its code', () async {
    final (code, events, _) = await runJob('event-error');
    expect(code, 1);
    expect(events.last, {
      'type': 'error',
      'message': '限制請求頻率',
      'code': 'rate_limited',
    });
  });

  test('falls back to the engine\'s plain error line', () async {
    final (code, events, _) = await runJob('plain-error');
    expect(code, 1);
    expect(events.last, {
      'type': 'error',
      'message': '請稍後再試',
      'code': 'rate_limited',
    });
  });

  test('an error without a code is relayed without one', () async {
    final (code, events, _) = await runJob('uncoded-error');
    expect(code, 1);
    expect(events.last, {'type': 'error', 'message': '找不到這本書'});
  });

  test('a file that fails post-processing fails the job at once', () async {
    // The engine would run for another minute; runJob allows 30 s.
    final (code, events, _) = await runJob('broken');
    expect(code, 1);
    expect(errorOf(events), contains('不是有效的 EPUB'));
    // Says nothing about the site, unlike an engine's own failure.
    expect(events.lastWhere((e) => e['type'] == 'error')['local'], isTrue);
    expect(events.where((e) => e['type'] == 'file'), isEmpty);
  });

  test('a requested volume without output fails the job', () async {
    final (code, events, _) = await runJob('short');
    expect(code, 1);
    // The engine's failure, so it counts against the source.
    expect(events.last, isNot(contains('local')));
    expect(errorOf(events), '下載引擎沒有產生這些分卷：v2');
    // The volume that did arrive still reaches the library.
    expect(events.where((e) => e['type'] == 'file'), hasLength(1));
  });
}
