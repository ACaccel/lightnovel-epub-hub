import 'dart:async';
import 'dart:io';

import 'package:lightnovel_epub_hub/catalog/indexer.dart';
import 'package:lightnovel_epub_hub/catalog/probe_indexer.dart';
import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/follow/follow_checker.dart';
import 'package:lightnovel_epub_hub/health/source_health.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:lightnovel_epub_hub/library/quality_backfill.dart';
import 'package:lightnovel_epub_hub/library/script_layout.dart';
import 'package:lightnovel_epub_hub/probe/probe_service.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
import 'package:lightnovel_epub_hub/sources/sources.dart';
import 'package:lightnovel_epub_hub/transfer/transfer.dart';
import 'package:lightnovel_epub_hub/update/upstream_check.dart';
import 'package:lightnovel_epub_hub/web/api.dart';
import 'package:lightnovel_epub_hub/web/opds.dart';
import 'package:lightnovel_epub_hub/web/static_files.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

const _listingUrl =
    'https://www.bilinovel.com/wenku/lastupdate_0_0_0_0_0_0_0_{page}_0.html';
// The same listing filtered to region 3, "Web轻小说".
const _webListingUrl =
    'https://www.bilinovel.com/wenku/lastupdate_0_0_0_3_0_0_0_{page}_0.html';
const _userAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

class Config {
  final String dataDir;
  final String webDir;
  final String host;
  final int port;
  final JobCommand jobCommand;
  final String enginesDir;
  final String upstreamVersion;
  final bool upstreamCheck;

  Config._(
    this.dataDir,
    this.webDir,
    this.host,
    this.port,
    this.jobCommand,
    this.enginesDir,
    this.upstreamVersion,
    this.upstreamCheck,
  );

  /// Reads configuration from the environment and fails fast when invalid.
  factory Config.fromEnvironment() {
    final env = Platform.environment;
    final errors = <String>[];
    final port = int.tryParse(env['PORT'] ?? '8445');
    if (port == null || port < 1 || port > 65535) errors.add('PORT is invalid');
    final dataDir = env['DATA_DIR'] ?? 'data';
    final webDir = env['WEB_DIR'] ?? 'web';
    if (!Directory(webDir).existsSync()) errors.add('WEB_DIR $webDir missing');
    final jobBin = env['JOB_BIN'];
    final jobCommand = jobBin == null
        ? JobCommand(Platform.resolvedExecutable, [
            'run',
            p.absolute('bin/job.dart'),
          ])
        : JobCommand(jobBin);
    if (jobBin != null && !File(jobBin).existsSync()) {
      errors.add('JOB_BIN $jobBin missing');
    }
    final enginesDir = env['ENGINES_DIR'] ?? 'engines';
    if (!Directory(enginesDir).existsSync()) {
      errors.add('ENGINES_DIR $enginesDir missing');
    }
    final versionFile = env['UPSTREAM_VERSION_FILE'];
    final upstreamVersion =
        env['UPSTREAM_VERSION'] ??
        (versionFile != null && File(versionFile).existsSync()
            ? File(versionFile).readAsStringSync().trim()
            : 'unknown');
    if (errors.isNotEmpty) {
      stderr.writeln('Invalid configuration:\n  ${errors.join('\n  ')}');
      exit(78);
    }
    return Config._(
      p.absolute(dataDir),
      p.absolute(webDir),
      env['HOST'] ?? '127.0.0.1',
      port!,
      jobCommand,
      p.absolute(enginesDir),
      upstreamVersion,
      env['UPSTREAM_CHECK'] != '0',
    );
  }
}

Future<void> main() async {
  final config = Config.fromEnvironment();
  for (final sub in ['library', 'jobs', 'cache', 'logs']) {
    Directory(p.join(config.dataDir, sub)).createSync(recursive: true);
  }
  // Upstream's global logger writes bili_novel.log into the cwd.
  Directory.current = p.join(config.dataDir, 'logs');

  final db = openAppDatabase(p.join(config.dataDir, 'app.db'));
  // Before any job starts, so new files and old ones share one layout.
  final moved = await migrateLibraryLayout(
    db,
    p.join(config.dataDir, 'library'),
  );
  if (moved > 0) stdout.writeln('Moved $moved library files into 繁體/ and 简体/');
  final engines = EngineRegistry.load(config.enginesDir);
  final httpClient = http.Client();

  Future<String> Function(int page) listing(String url) => (page) async {
    final res = await httpClient
        .get(
          Uri.parse(url.replaceFirst('{page}', '$page')),
          headers: {'User-Agent': _userAgent, 'Accept-Language': 'zh-CN'},
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw HttpException('listing page $page: HTTP ${res.statusCode}');
    }
    return res.body;
  };
  final indexer = CatalogIndexer(
    db,
    fetchPage: listing(_listingUrl),
    fetchWebPage: listing(_webListingUrl),
  );
  final indexers = <String, SourceIndexer>{
    bilinovel: indexer,
    for (final source in engines.sources)
      if (engines.forSource(source)!.supports('probe'))
        source: ProbeIndexer(
          db,
          source: source,
          probe: engines.forSource(source)!.probe,
        ),
  };
  final health = SourceHealth(
    db,
    sources: engines.sources.toList(),
    check: (source) async {
      final id = healthProbeBooks[source];
      if (id == null) return;
      final info = await engines.require(source).info(id);
      if (info.title.isEmpty || info.volumes.isEmpty) {
        throw StateError('書籍 $id 讀不到書名或卷次，網站可能改版');
      }
    },
  );
  final runner = JobRunner(
    db,
    dataDir: config.dataDir,
    command: config.jobCommand,
    engineDir: (source) => engines.forSource(source)?.dir,
    onFinished: (source, error) => health.report(source, error: error),
  )..start();
  final probes = ProbeService(
    store: ProbeStore(db),
    inspect: (source, id, volumes) =>
        engines.require(source).inspect(id, volumes),
    supports: (source) =>
        engines.forSource(source)?.supports('inspect') ?? false,
    onBatch: (source, error) => health.report(source, error: error),
  );
  final follows = FollowChecker(
    db,
    fetchNovel: (source, id) => engines.require(source).info(id),
    runner: runner,
    onNotDownloaded: probes.requestFollowed,
  );
  final upstreamCheck = UpstreamCheck(
    db,
    current: config.upstreamVersion,
    enabled: config.upstreamCheck,
  );
  // After an import or its undo, the same steps as a start: resume the
  // queue, then recompute what derives from the replaced rows.
  final transfer = Transfer(
    db,
    dataDir: config.dataDir,
    busy: () => runner.busy,
    afterImport: () async {
      runner.start();
      await refreshCatalogKeys(db);
      await backfillQuality(db, runner.libraryDir);
    },
  );
  final api = Api(
    db: db,
    dataDir: config.dataDir,
    indexers: indexers,
    engines: engines,
    runner: runner,
    follows: follows,
    upstream: upstreamCheck,
    probes: probes,
    transfer: transfer,
    health: health,
  );

  final opds = Opds(
    library: api.libraryBooks,
    sourceLabels: {
      for (final s in engines.sources)
        if (sources[s] != null) s: sources[s]!.label,
    },
  );
  final handler = const Pipeline()
      .addMiddleware(_errorBoundary)
      .addHandler(
        Cascade()
            .add(api.handler)
            .add(opds.handler)
            .add(webUiHandler(config.webDir))
            .handler,
      );
  final server = await shelf_io.serve(handler, config.host, config.port);
  server.autoCompress = true;
  stdout.writeln('Listening on http://${config.host}:${config.port}');

  // Each task decides internally whether it is due, so an hourly tick is
  // enough and a restart never causes a burst of requests.
  // Sources index independently, so a slow site never holds up another.
  Future<void> tick() async {
    await upstreamCheck.checkIfDue();
    // A full crawl takes hours; the source check must not wait for it.
    final checked = health.checkIfDue();
    await Future.wait([
      for (final i in indexers.values)
        i.ensureFresh().whenComplete(() => health.observeIndexer(i)),
    ]);
    await checked;
    await follows.checkIfDue();
  }

  unawaited(
    refreshCatalogKeys(db).then(
      (_) => tick(),
      onError: (Object e) => stderr.writeln('catalog key refresh failed: $e'),
    ),
  );
  unawaited(
    backfillQuality(db, runner.libraryDir).then((n) {
      if (n > 0) stdout.writeln('Analysed $n library files');
    }, onError: (Object e) => stderr.writeln('quality backfill failed: $e')),
  );
  Timer.periodic(const Duration(hours: 1), (_) => unawaited(tick()));

  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    signal.watch().listen((_) async {
      await server.close(force: true);
      db.close();
      exit(0);
    });
  }
}

Handler _errorBoundary(Handler inner) => (request) async {
  try {
    return await inner(request);
  } catch (e, st) {
    stderr.writeln('${request.method} ${request.requestedUri}: $e\n$st');
    return Response.internalServerError(
      body: '{"error":"伺服器內部錯誤"}',
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }
};
