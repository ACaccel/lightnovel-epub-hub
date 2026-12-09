import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A shell engine answering like a real one: info for book 1, an error for
/// anything else, and a probe stream with a log line mixed in.
const _script = r'''#!/bin/sh
case "$1" in
  info)
    if [ "$2" = 1 ]; then
      echo 'log line'
      echo '{"id":"1","title":"书","author":"某","tags":["a",""],"blocked":true,"volumes":[{"name":"第一卷","chapterCount":3,"key":"k","hasIllustrations":true}]}'
    else
      echo '{"error":"找不到书"}'; exit 2
    fi ;;
  probe)
    echo '{"id":"5","title":"甲","updated":"2026-01-02","words":123}'
    echo 'pacing...'
    echo '{"id":"6","missing":true}' ;;
  inspect)
    grep -q '"checkImages":1' "$2" || exit 3
    echo '{"volume":"第一卷","creditLines":["台版 转自 轻之国度"],"illustrations":14,"imagesChecked":1,"imagesDead":0,"sampleChars":null,"blocked":false}'
    echo 'waiting 4 s'
    echo '{"volume":"第二卷","error":"找不到這一卷"}'
    echo '{"error":"HTTP 429"}'; exit 1 ;;
  *) exit 64 ;;
esac
''';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('engine_test');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Directory engineDir(String id, Map<String, Object?> manifest) {
    final d = Directory(p.join(dir.path, id))..createSync();
    File(p.join(d.path, 'engine.json')).writeAsStringSync(jsonEncode(manifest));
    final script = File(p.join(d.path, 'run.sh'))..writeAsStringSync(_script);
    Process.runSync('chmod', ['+x', script.path]);
    return d;
  }

  Map<String, Object?> manifest(String id, List<String> sources) => {
    'id': id,
    'name': id,
    'sources': sources,
    'upstream': {'repo': 'r', 'ref': 'v1', 'license': 'MIT'},
    'runtime': 'python',
    'command': ['{dir}/run.sh'],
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

  test('registry maps sources to the first engine by directory order', () {
    engineDir('a', manifest('a', ['s1']));
    engineDir('b', manifest('b', ['s1', 's2']));
    final reg = EngineRegistry.load(dir.path);
    expect(reg.forSource('s1')!.manifest.id, 'a');
    expect(reg.forSource('s2')!.manifest.id, 'b');
    expect(reg.forSource('none'), isNull);
    expect(() => reg.require('none'), throwsA(isA<EngineException>()));
    expect(
      reg.forSource('s1')!.command('info', ['1']).first,
      p.join(dir.path, 'a', 'run.sh'),
    );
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
    File(p.join(d.path, 'run.sh')).writeAsStringSync(
      '#!/bin/sh\necho "starting" >&2\necho "Traceback: boom" >&2\nexit 1\n',
    );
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
    File(p.join(d.path, 'run.sh')).writeAsStringSync('#!/bin/sh\nexit 3\n');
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

  test('a slow info call times out', () async {
    final d = engineDir('a', manifest('a', ['s']));
    File(p.join(d.path, 'run.sh')).writeAsStringSync('#!/bin/sh\nsleep 5\n');
    final engine = EngineClient(
      EngineManifest.fromJson(manifest('a', ['s'])),
      d.path,
      infoTimeout: const Duration(milliseconds: 200),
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
