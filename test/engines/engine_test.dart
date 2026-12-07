import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/engines/engine.dart';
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
    'capabilities': ['info', 'download', 'probe'],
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
}
