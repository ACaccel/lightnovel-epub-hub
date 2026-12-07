import 'dart:async';
import 'dart:io';

import 'package:bili_novel_server/catalog/indexer.dart';
import 'package:bili_novel_server/db.dart';
import 'package:bili_novel_server/follow/follow_checker.dart';
import 'package:bili_novel_server/jobs/job_runner.dart';
import 'package:bili_novel_server/library/quality_backfill.dart';
import 'package:bili_novel_server/update/upstream_check.dart';
import 'package:bili_novel_server/upstream/adapter.dart';
import 'package:bili_novel_server/web/api.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_static/shelf_static.dart';

const _listingUrl =
    'https://www.bilinovel.com/wenku/lastupdate_0_0_0_0_0_0_0_{page}_0.html';
const _userAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

class Config {
  final String dataDir;
  final String webDir;
  final String host;
  final int port;
  final JobCommand jobCommand;
  final String upstreamVersion;
  final bool upstreamCheck;

  Config._(
    this.dataDir,
    this.webDir,
    this.host,
    this.port,
    this.jobCommand,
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
  final upstream = UpstreamClient();
  final httpClient = http.Client();

  final indexer = CatalogIndexer(
    db,
    fetchPage: (page) async {
      final res = await httpClient
          .get(
            Uri.parse(_listingUrl.replaceFirst('{page}', '$page')),
            headers: {'User-Agent': _userAgent, 'Accept-Language': 'zh-CN'},
          )
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw HttpException('listing page $page: HTTP ${res.statusCode}');
      }
      return res.body;
    },
  );
  final runner = JobRunner(
    db,
    dataDir: config.dataDir,
    command: config.jobCommand,
  )..start();
  final follows = FollowChecker(
    db,
    fetchNovel: upstream.fetchNovel,
    runner: runner,
  );
  final upstreamCheck = UpstreamCheck(
    db,
    current: config.upstreamVersion,
    enabled: config.upstreamCheck,
  );
  final api = Api(
    db: db,
    dataDir: config.dataDir,
    indexer: indexer,
    runner: runner,
    follows: follows,
    upstream: upstreamCheck,
    fetchNovel: upstream.fetchNovel,
  );

  final handler = const Pipeline()
      .addMiddleware(_errorBoundary)
      .addHandler(
        Cascade()
            .add(api.router.call)
            .add(
              createStaticHandler(config.webDir, defaultDocument: 'index.html'),
            )
            .handler,
      );
  final server = await shelf_io.serve(handler, config.host, config.port);
  server.autoCompress = true;
  stdout.writeln('Listening on http://${config.host}:${config.port}');

  // Each task decides internally whether it is due, so an hourly tick is
  // enough and a restart never causes a burst of requests.
  Future<void> tick() async {
    await upstreamCheck.checkIfDue();
    await indexer.ensureFresh();
    await follows.checkIfDue();
  }

  unawaited(tick());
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
