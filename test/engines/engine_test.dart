import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/dart_program.dart';

/// An engine answering like a real one: info for book 1, an error for
/// anything else, and a probe stream with a log line mixed in. A `mode` file
/// in its directory turns it into a broken engine instead.
const _program = r'''
import 'dart:convert';
import 'dart:io';

void out(String line) => stdout.add(utf8.encode('$line\n'));

Future<void> main(List<String> args) async {
  final mode = File('${Platform.environment['ENGINE_DIR']}/mode');
  switch (mode.existsSync() ? mode.readAsStringSync().trim() : '') {
    case 'stderr':
      stderr.add(utf8.encode('starting\nTraceback: boom\n'));
      exitCode = 1;
      return;
    case 'exit3':
      exitCode = 3;
      return;
    case 'sleep':
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      File('${Platform.environment['ENGINE_DIR']}/survived').createSync();
      return;
  }
  switch (args.isEmpty ? '' : args.first) {
    case 'info':
      if (args[1] == '1') {
        out('log line');
        out('{"id":"1","title":"书","author":"某","tags":["a",""],"blocked":true,"volumes":[{"name":"第一卷","chapterCount":3,"key":"k","hasIllustrations":true}]}');
      } else {
        out('{"error":"找不到书"}');
        exitCode = 2;
      }
    case 'probe':
      out('{"id":"5","title":"甲","updated":"2026-01-02","words":123}');
      out('pacing...');
      out('{"id":"6","missing":true}');
    case 'inspect':
      if (!File(args[1]).readAsStringSync().contains('"checkImages":1')) {
        exitCode = 3;
        return;
      }
      out('{"volume":"第一卷","creditLines":["台版 转自 轻之国度"],"illustrations":14,"imagesChecked":1,"imagesDead":0,"sampleChars":null,"blocked":false}');
      out('waiting 4 s');
      out('{"volume":"第二卷","error":"找不到這一卷"}');
      out('{"error":"HTTP 429"}');
      exitCode = 1;
    default:
      exitCode = 64;
  }
}
''';

void main() {
  late Directory dir;
  late List<String> program;

  setUpAll(() async => program = await dartProgram(_program));

  setUp(() {
    dir = Directory.systemTemp.createTempSync('engine_test');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Directory engineDir(String id, Map<String, Object?> manifest) {
    final d = Directory(p.join(dir.path, id))..createSync();
    File(p.join(d.path, 'engine.json')).writeAsStringSync(jsonEncode(manifest));
    return d;
  }

  Map<String, Object?> manifest(String id, List<String> sources) => {
    'id': id,
    'name': id,
    'sources': sources,
    'upstream': {'repo': 'r', 'ref': 'v1', 'license': 'MIT'},
    'runtime': 'python',
    'command': program,
    'capabilities': ['info', 'download', 'probe', 'inspect'],
  };

  test('manifest requires id, sources, command, info and download', () {
    expect(
      () => EngineManifest.fromJson({
        'id': 'x',
        'capabilities': ['info'],
      }),
      throwsFormatException,
    );
    final m = EngineManifest.fromJson(manifest('x', ['s']));
    expect(m.upstreamRef, 'v1');
    expect(m.capabilities, contains('probe'));
  });

  test('Windows uses command_windows when the manifest has one', () {
    final linux = {
      ...manifest('x', ['s']),
      'command': ['{dir}/run.sh'],
    };
    final both = EngineManifest.fromJson({
      ...linux,
      'command_windows': ['{dir}/run.exe', '--quiet'],
    });
    expect(EngineClient(both, '/e', windows: true).command('info', ['1']), [
      '/e/run.exe',
      '--quiet',
      'info',
      '1',
    ]);
    expect(EngineClient(both, '/e', windows: false).command('info', ['1']), [
      '/e/run.sh',
      'info',
      '1',
    ]);
    final linuxOnly = EngineManifest.fromJson(linux);
    expect(
      EngineClient(linuxOnly, '/e', windows: true).command('info').first,
      '/e/run.sh',
    );
    expect(
      () => EngineManifest.fromJson({...linux, 'command_windows': <String>[]}),
      throwsFormatException,
    );
  });

  test('registry maps sources to the first engine by directory order', () {
    engineDir('a', manifest('a', ['s1']));
    engineDir('b', manifest('b', ['s1', 's2']));
    final reg = EngineRegistry.load(dir.path);
    expect(reg.forSource('s1')!.manifest.id, 'a');
    expect(reg.forSource('s2')!.manifest.id, 'b');
    expect(reg.forSource('none'), isNull);
    expect(() => reg.require('none'), throwsA(isA<EngineException>()));
    expect(reg.forSource('s1')!.command('info', ['1']), [
      ...program,
      'info',
      '1',
    ]);
    expect(reg.forSource('s1')!.dir, p.join(dir.path, 'a'));
  });

  test('info parses the last JSON line and surfaces engine errors', () async {
    engineDir('a', manifest('a', ['s']));
    final engine = EngineRegistry.load(dir.path).require('s');
    final info = await engine.info(1);
    expect(info.title, '书');
    expect(info.tags, ['a']);
    expect(info.blocked, isTrue);
    expect(info.volumes.single.hasIllustrations, isTrue);
    await expectLater(
      engine.info(2),
      throwsA(
        isA<EngineException>().having((e) => e.message, 'message', '找不到书'),
      ),
    );
  });

  test('probe streams entries and skips log lines', () async {
    engineDir('a', manifest('a', ['s']));
    final entries = await EngineRegistry.load(
      dir.path,
    ).require('s').probe(5, 6).toList();
    expect(entries.map((e) => e.id), [5, 6]);
    expect(entries.first.words, '123');
    expect(entries.first.updated, '2026-01-02');
    expect(entries.last.missing, isTrue);
  });

  test('inspect streams volumes, then reports the engine error', () async {
    engineDir('a', manifest('a', ['s']));
    final engine = EngineRegistry.load(dir.path).require('s');
    final seen = <VolumeInspection>[];
    await expectLater(
      engine.inspect(1, ['第一卷', '第二卷']).forEach(seen.add),
      throwsA(
        isA<EngineException>().having((e) => e.message, 'message', 'HTTP 429'),
      ),
    );
    expect(seen.map((v) => v.volume), ['第一卷', '第二卷']);
    expect(seen.first.creditLines, ['台版 转自 轻之国度']);
    expect(seen.first.illustrations, 14);
    expect(seen.first.sampleChars, isNull);
    expect(seen.last.error, '找不到這一卷');
    expect(
      VolumeInspection.fromJson(seen.first.toJson()).toJson(),
      seen.first.toJson(),
    );
  });

  test('commands an engine does not support are refused up front', () async {
    final d = engineDir('a', manifest('a', ['s']));
    final json =
        jsonDecode(File(p.join(d.path, 'engine.json')).readAsStringSync())
            as Map<String, Object?>;
    json['capabilities'] = ['info', 'download'];
    File(p.join(d.path, 'engine.json')).writeAsStringSync(jsonEncode(json));
    final engine = EngineRegistry.load(dir.path).require('s');
    expect(engine.supports('probe'), isFalse);
    await expectLater(
      engine.probe(1, 2).toList(),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      engine.inspect(1, ['x']).toList(),
      throwsA(isA<EngineException>()),
    );
  });

  test(
    'a missing executable is reported, not thrown as a process error',
    () async {
      final m = manifest('a', ['s'])..['command'] = ['{dir}/absent'];
      engineDir('a', m);
      final engine = EngineRegistry.load(dir.path).require('s');
      await expectLater(
        engine.info(1),
        throwsA(
          isA<EngineException>().having(
            (e) => e.message,
            'm',
            contains('cannot start a'),
          ),
        ),
      );
      await expectLater(
        engine.inspect(1, ['x']).toList(),
        throwsA(
          isA<EngineException>().having(
            (e) => e.message,
            'm',
            contains('cannot start a'),
          ),
        ),
      );
    },
  );

  test('without a JSON answer the error is the last stderr line', () async {
    final d = engineDir('a', manifest('a', ['s']));
    File(p.join(d.path, 'mode')).writeAsStringSync('stderr');
    final engine = EngineRegistry.load(dir.path).require('s');
    await expectLater(
      engine.info(1),
      throwsA(
        isA<EngineException>().having((e) => e.message, 'm', 'Traceback: boom'),
      ),
    );
    await expectLater(
      engine.inspect(1, ['x']).toList(),
      throwsA(
        isA<EngineException>().having((e) => e.message, 'm', 'Traceback: boom'),
      ),
    );
  });

  test('a silent failure names the exit code', () async {
    final d = engineDir('a', manifest('a', ['s']));
    File(p.join(d.path, 'mode')).writeAsStringSync('exit3');
    final engine = EngineRegistry.load(dir.path).require('s');
    await expectLater(
      engine.info(1),
      throwsA(
        isA<EngineException>().having(
          (e) => e.message,
          'm',
          'a info exited with 3',
        ),
      ),
    );
    await expectLater(
      engine.probe(1, 2).toList(),
      throwsA(
        isA<EngineException>().having(
          (e) => e.message,
          'm',
          'probe exited with 3',
        ),
      ),
    );
  });

  test('a slow info call times out and ends the engine', () async {
    final d = engineDir('a', manifest('a', ['s']));
    File(p.join(d.path, 'mode')).writeAsStringSync('sleep');
    final engine = EngineClient(
      EngineManifest.fromJson(manifest('a', ['s'])),
      d.path,
      infoTimeout: const Duration(milliseconds: 500),
    );
    await expectLater(
      engine.info(1),
      throwsA(
        isA<EngineException>().having(
          (e) => e.message,
          'm',
          contains('timed out'),
        ),
      ),
    );
    // An engine left running would wake up and leave this file.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(File(p.join(d.path, 'survived')).existsSync(), isFalse);
  });

  test(
    'the registry needs its directory and skips folders without a manifest',
    () {
      expect(
        () => EngineRegistry.load(p.join(dir.path, 'nowhere')),
        throwsA(isA<FileSystemException>()),
      );
      Directory(p.join(dir.path, 'empty')).createSync();
      engineDir('a', manifest('a', ['s']));
      final reg = EngineRegistry.load(dir.path);
      expect(reg.sources, {'s'});
      expect(reg.engines.map((e) => e.manifest.id), ['a']);
    },
  );

  test('EngineRegistry.of lets the first engine serve a shared source', () {
    final a = EngineClient(EngineManifest.fromJson(manifest('a', ['s'])), '/a');
    final b = EngineClient(EngineManifest.fromJson(manifest('b', ['s'])), '/b');
    expect(EngineRegistry.of([a, b]).forSource('s'), same(a));
  });
}
