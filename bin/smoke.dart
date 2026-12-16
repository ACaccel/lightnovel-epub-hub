// Post-build check run by scripts/update.sh inside a candidate image: proves
// that OpenCC and SQLite load, that the catalog snapshot is there and
// readable, and that every engine passes its offline
// selftest and can fetch a known book from its site. `--offline` skips the
// site fetches, for CI runners whose addresses the sites may block.
import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/bundle.dart';
import 'package:lightnovel_epub_hub/catalog/seed.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/health/source_health.dart';
import 'package:lightnovel_epub_hub/text/opencc.dart';

Future<void> main(List<String> args) async {
  final offline = args.contains('--offline');
  final engines = EngineRegistry.load(
    Platform.environment['ENGINES_DIR'] ?? inBundle('engines') ?? 'engines',
  );
  final catalogSeed = File(catalogSeedPath).absolute;
  // Engines may write logs to their cwd (upstream bili_novel_packer does).
  Directory.current = Directory.systemTemp.createTempSync('smoke');
  final checks = <String, Future<void> Function()>{
    'sqlite': () async => openMemoryDatabase().close(),
    'opencc': () async {
      final out = await openccConvert(['头发'], 's2tw');
      if (out.single != '頭髮') throw StateError('unexpected: $out');
    },
    'catalog snapshot': () async {
      final counts = readCatalogSeedCounts(catalogSeed);
      if (counts.isEmpty) throw StateError('no books in ${catalogSeed.path}');
      stdout.writeln(
        '  ${counts.entries.map((e) => '${e.key} ${e.value}').join(', ')}',
      );
    },
    for (final engine in engines.engines) ...{
      if (engine.supports('selftest'))
        'engine ${engine.manifest.id} selftest': () async {
          final argv = engine.command('selftest');
          final r = await Process.run(
            argv.first,
            argv.skip(1).toList(),
            environment: engine.environment,
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
          if (r.exitCode != 0) {
            throw StateError('exit ${r.exitCode}: ${r.stdout}${r.stderr}');
          }
        },
      if (!offline)
        for (final source in engine.manifest.sources)
          if (healthProbeBooks[source] case final id?)
            'engine ${engine.manifest.id} info $source/$id': () async {
              final info = await engine.info(id);
              if (info.title.isEmpty || info.volumes.isEmpty) {
                throw StateError('book $id parsed without title or volumes');
              }
              stdout.writeln(
                '  ${info.title}: ${info.volumes.length} volume(s)',
              );
            },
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
