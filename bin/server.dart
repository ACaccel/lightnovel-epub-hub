import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lightnovel_epub_hub/bundle.dart';
import 'package:lightnovel_epub_hub/catalog/indexer.dart';
import 'package:lightnovel_epub_hub/catalog/probe_indexer.dart';
import 'package:lightnovel_epub_hub/catalog/seed.dart';
import 'package:lightnovel_epub_hub/catalog/work_key.dart';
import 'package:lightnovel_epub_hub/config.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/engine.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/follow/follow_checker.dart';
import 'package:lightnovel_epub_hub/health/source_health.dart';
import 'package:lightnovel_epub_hub/jobs/job_runner.dart';
import 'package:lightnovel_epub_hub/library/location.dart';
import 'package:lightnovel_epub_hub/library/quality_backfill.dart';
import 'package:lightnovel_epub_hub/library/script_layout.dart';
import 'package:lightnovel_epub_hub/probe/probe_service.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
import 'package:lightnovel_epub_hub/sources/sources.dart';
import 'package:lightnovel_epub_hub/text/opencc.dart';
import 'package:lightnovel_epub_hub/transfer/transfer.dart';
import 'package:lightnovel_epub_hub/update/app_update.dart';
import 'package:lightnovel_epub_hub/update/upstream_check.dart';
import 'package:lightnovel_epub_hub/web/api.dart';
import 'package:lightnovel_epub_hub/web/host_check.dart';
import 'package:lightnovel_epub_hub/web/main_handler.dart';
import 'package:lightnovel_epub_hub/web/opds.dart';
import 'package:lightnovel_epub_hub/web/reader_port.dart' as reader_port;
import 'package:lightnovel_epub_hub/web/static_files.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

const _listingUrl =
    'https://www.bilinovel.com/wenku/lastupdate_0_0_0_0_0_0_0_{page}_0.html';
// The same listing filtered to region 3, "Web轻小说".
const _webListingUrl =
    'https://www.bilinovel.com/wenku/lastupdate_0_0_0_3_0_0_0_{page}_0.html';

/// `--shell`: started by the Windows app window, which shows the UI itself,
/// reads the `ready <url>` line from stdout, and closes stdin to stop the
/// server.
Future<void> main(List<String> args) async {
  final shell = args.contains('--shell');
  final config = Config.fromEnvironment();
  openccBin = config.openccBin;
  final url = 'http://127.0.0.1:${config.port}/';
  // A second double click finds the first copy running: show it instead of
  // failing to bind the port.
  if (windowsBundleRoot != null && !shell && await _answers(config.port)) {
    _openBrowser(url);
    exit(0);
  }
  for (final sub in ['library', 'jobs', 'cache', 'logs']) {
    Directory(p.join(config.dataDir, sub)).createSync(recursive: true);
  }
  final catalogSeed = File(config.catalogSeed);
  // Upstream's global logger writes bili_novel.log into the cwd.
  Directory.current = p.join(config.dataDir, 'logs');

  final db = openAppDatabase(p.join(config.dataDir, 'app.db'));
  final library = LibraryLocation(
    config.dataDir,
    configurable: windowsBundleRoot != null,
    programDir: windowsBundleRoot,
    db: db,
  );
  if (!library.available) {
    stderr.writeln('Library folder ${library.dir} is unavailable');
  } else {
    // Before any job starts, so new files and old ones share one layout.
    final moved = await migrateLibraryLayout(db, library.dir);
    if (moved > 0) {
      stdout.writeln('Moved $moved library files into 繁體/ and 简体/');
    }
  }
  final engines = EngineRegistry.load(config.enginesDir);
  final httpClient = http.Client();

  Future<String> Function(int page) listing(String url) => (page) async {
    final res = await httpClient
        .get(
          Uri.parse(url.replaceFirst('{page}', '$page')),
          headers: {'User-Agent': mobileUserAgent, 'Accept-Language': 'zh-CN'},
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode == 429) {
      // Typed like an engine's rate limit, so the source health does not
      // count it against the site.
      throw const EngineException(
        '嗶哩輕小說限制請求頻率（HTTP 429），請稍後再試',
        code: rateLimitedCode,
      );
    }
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
  // A new installation searches the shipped snapshot at once; the indexers
  // then update it instead of reading each site from the start.
  try {
    final seeded = importCatalogSeed(db, catalogSeed, sources: indexers.keys);
    for (final e in seeded.entries) {
      stdout.writeln('Catalog of ${e.key}: ${e.value} books from the snapshot');
    }
  } catch (e) {
    stderr.writeln('catalog snapshot ${catalogSeed.path} not used: $e');
  }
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
    onFinished: (source, error) => health.report(
      source,
      error: error?.message,
      rateLimited: isRateLimit(error),
    ),
    library: library,
  )..start();
  library.onMoveEnded = runner.resume;
  final probes = ProbeService(
    store: ProbeStore(db),
    inspect: (source, id, volumes) =>
        engines.require(source).inspect(id, volumes),
    supports: (source) =>
        engines.forSource(source)?.supports('inspect') ?? false,
    onBatch: (source, error) => health.report(
      source,
      error: error == null ? null : errorText(error),
      rateLimited: isRateLimit(error),
    ),
  );
  final follows = FollowChecker(
    db,
    fetchNovel: (source, id) => engines.require(source).info(id),
    runner: runner,
    onNotDownloaded: probes.requestFollowed,
  );
  final upstreamCheck = UpstreamCheck(
    db,
    targets: [
      for (final e in engines.engines)
        if (e.manifest.upstreamRepo.isNotEmpty)
          UpstreamTarget(
            engine: e.manifest.id,
            name: e.manifest.name,
            repo: e.manifest.upstreamRepo,
            // A Dart engine is built with the server and pinned in
            // pubspec.yaml; the build records that version, and the
            // manifest's ref is only a note.
            current: e.manifest.runtime == 'dart'
                ? config.upstreamVersion
                : e.manifest.upstreamRef,
          ),
    ],
    enabled: config.upstreamCheck,
    client: httpClient,
  );
  // After an import or its undo, the same steps as a start: resume the
  // queue, then recompute what derives from the replaced rows.
  final transfer = Transfer(
    db,
    dataDir: config.dataDir,
    busy: () => runner.busy,
    library: library,
    maxUploadBytes: config.importMaxBytes,
    afterImport: () async {
      runner.start();
      await refreshCatalogKeys(db);
      await backfillQuality(db, runner.libraryDir);
    },
  );
  // An import replaces the jobs table and job directories, so nothing may
  // start while it is applied; the held queue looks again by itself.
  runner.canStart = () => !transfer.working;
  // Only the app window can install an update, so a server started on its
  // own does not offer one.
  final appUpdate = shell && config.appVersion != null
      ? (AppUpdater(
          db,
          bundleRoot: windowsBundleRoot!,
          dataDir: config.dataDir,
          current: config.appVersion!,
          runner: runner,
          busy: () => transfer.working || library.moving,
          announce: stdout.writeln,
          feed: config.appUpdateFeed,
          client: httpClient,
        )..onStart())
      : null;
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
    bundle: windowsBundleRoot != null,
    appUpdate: appUpdate,
    readerPort: config.readerPort,
    readerUrl: config.readerUrl,
    client: httpClient,
  );

  final sourceLabels = {
    for (final s in engines.sources)
      if (sources[s] != null) s: sources[s]!.label,
  };
  final opds = Opds(library: api.listing.books, sourceLabels: sourceLabels);
  // The main port has no login, so in every build it answers only to the
  // names it is meant to be reached by: the loopback ones and those the
  // deployment lists (its tailnet name). A website that rebinds its own name
  // to this address, the loopback address included, is refused by its Host.
  final handler = const Pipeline()
      .addMiddleware(_errorBoundary)
      .addMiddleware(allowedHostsOnly(config.allowedHosts))
      .addHandler(
        mainHandler(
          api: api.handler,
          catalog: opds.handler,
          webUi: webUiHandler(config.webDir),
        ),
      );
  final server = await shelf_io.serve(handler, config.host, config.port);
  server.autoCompress = true;
  stdout.writeln('Listening on http://${config.host}:${config.port}');
  // Deployments without a private network publish this port instead of the
  // main one: it carries the catalog and the files, never the UI or the API.
  // Readers reach it by whatever address the network gives the server, so
  // it has no Host check; its password is what keeps other websites out.
  HttpServer? readerServer;
  if (config.readerPort case final readerPort?) {
    readerServer = await shelf_io.serve(
      const Pipeline()
          .addMiddleware(_errorBoundary)
          .addHandler(
            reader_port.readerPort(
              catalog: Opds(
                library: api.listing.books,
                sourceLabels: sourceLabels,
                siteCovers: false,
              ).handler,
              files: api.fileHandler,
              password: config.readerPassword,
            ),
          ),
      config.host,
      readerPort,
    );
    readerServer.autoCompress = true;
    stdout.writeln(
      'Reader catalog (read-only) on http://${config.host}:$readerPort'
      '${config.readerPassword == null ? ', no password' : ''}',
    );
  }
  if (shell) {
    stdout.writeln('ready $url');
  } else if (windowsBundleRoot != null) {
    stdout.writeln('輕小說 EPUB 匯流站已啟動：$url');
    stdout.writeln('關閉這個視窗即可停止。');
    _openBrowser(url);
  }

  // Each task decides internally whether it is due, so an hourly tick is
  // enough and a restart never causes a burst of requests.
  // Sources index independently, so a slow site never holds up another.
  // Each task catches its own failures; this guard keeps one that slips
  // through from ending the process, and the next tick tries again.
  Future<void> tick() async {
    try {
      await upstreamCheck.checkIfDue();
      await appUpdate?.checkIfDue();
      // A full crawl takes hours; the source check must not wait for it.
      final checked = health.checkIfDue();
      await Future.wait([
        for (final i in indexers.values)
          i.ensureFresh().whenComplete(() => health.observeIndexer(i)),
      ]);
      await checked;
      await follows.checkIfDue();
    } catch (e, st) {
      stderr.writeln('scheduled tasks failed: $e\n$st');
    }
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

  Future<void> stop() async {
    await server.close(force: true);
    await readerServer?.close(force: true);
    runner.shutdown();
    db.close();
    exit(0);
  }

  // Windows only delivers SIGINT (Ctrl+C); watching SIGTERM throws there.
  for (final signal in [
    ProcessSignal.sigint,
    if (!Platform.isWindows) ProcessSignal.sigterm,
  ]) {
    signal.watch().listen((_) => unawaited(stop()));
  }
  // The app window closes stdin on exit, and the pipe also closes when the
  // window crashes, so the server never outlives it.
  if (shell) stdin.listen(null, onDone: () => unawaited(stop()));
}

/// Whether something already accepts connections on the local [port].
Future<bool> _answers(int port) async {
  try {
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 1),
    );
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

/// Opens [url] in the default browser (Windows build only).
void _openBrowser(String url) {
  unawaited(
    Process.run('explorer.exe', [url]).then<void>(
      (_) {},
      onError: (Object e) => stderr.writeln('cannot open the browser: $e'),
    ),
  );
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
