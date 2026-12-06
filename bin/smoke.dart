// Post-build check run by scripts/update.sh inside a candidate image: proves
// that the pinned upstream still compiles against the adapter, can reach the
// site and parse a known book, and that OpenCC and SQLite load.
import 'dart:io';

import 'package:bili_novel_server/db.dart';
import 'package:bili_novel_server/text/opencc.dart';
import 'package:bili_novel_server/upstream/adapter.dart';

const _probeBookId = 1000;

Future<void> main() async {
  final checks = <String, Future<void> Function()>{
    'sqlite': () async => openMemoryDatabase().close(),
    'opencc': () async {
      final out = await openccConvert(['头发'], 's2tw');
      if (out.single != '頭髮') throw StateError('unexpected: $out');
    },
    'upstream': () async {
      Directory.current = Directory.systemTemp.createTempSync('smoke');
      final info = await UpstreamClient().fetchNovel(_probeBookId);
      if (info.title.isEmpty || info.volumes.isEmpty) {
        throw StateError('book $_probeBookId parsed without title or volumes');
      }
      stdout.writeln('  ${info.title}: ${info.volumes.length} volume(s)');
    },
  };
  var failed = false;
  for (final entry in checks.entries) {
    try {
      await entry.value();
      stdout.writeln('ok   ${entry.key}');
    } catch (e) {
      failed = true;
      stdout.writeln('FAIL ${entry.key}: $e');
    }
  }
  exit(failed ? 1 : 0);
}
