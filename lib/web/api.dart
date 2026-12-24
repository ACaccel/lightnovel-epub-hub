import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import '../catalog/book_ref.dart';
import '../catalog/normalize.dart';
import '../catalog/search.dart';
import '../catalog/source_indexer.dart';
import '../catalog/works.dart';
import '../db.dart';
import '../engines/engine.dart';
import '../engines/protocol.dart';
import '../epub/cover.dart';
import '../epub/image_type.dart';
import '../epub/quality.dart';
import '../follow/follow_checker.dart';
import '../health/source_health.dart';
import '../jobs/job_runner.dart';
import '../library/convert.dart';
import '../library/folder_names.dart';
import '../library/library_book.dart';
import '../library/location.dart';
import '../library/zip_names.dart';
import '../probe/probe_service.dart';
import '../probe/probe_store.dart';
import '../sources/preference.dart';
import '../sources/sources.dart';
import '../text/display_text.dart';
import '../text/script.dart';
import '../transfer/transfer.dart';
import '../update/app_update.dart';
import '../update/upstream_check.dart';
import 'settle.dart';

const _boolSettings = {'defaultMerge': false};

/// How long a book page waits for the work's other sources. One still being
/// looked up after this is sent as pending, and the page asks again.
const otherSourceWait = Duration(seconds: 3);

/// The largest JSON request body the API reads. Its own requests are a few
/// kilobytes at most (a list of ids); without a limit one request could
/// fill the server's memory.
const maxJsonBodyBytes = 1024 * 1024;

/// Redirects a cover fetch follows, each checked like the first address.
const _maxCoverRedirects = 3;

/// JSON API consumed by web/app.js.
class Api {
  final Database db;
  final String dataDir;
  final Map<String, SourceIndexer> indexers;
  final EngineRegistry engines;
  final JobRunner runner;
  final FollowChecker follows;
  final UpstreamCheck upstream;
  final ProbeService probes;
  final Transfer transfer;
  final SourceHealth health;

  /// Running as the Windows build, which serves this computer only: the UI
  /// hides the reader catalog and may move the library.
  final bool bundle;

  /// The Windows app's self-update; null elsewhere.
  final AppUpdater? appUpdate;

  /// The read-only port that serves the reader catalog to the local
  /// network, when one is configured; the UI shows it next to the catalog
  /// address.
  final int? readerPort;

  /// The address other devices reach that port by, when the deployment
  /// states it; without it the UI can only show the port.
  final String? readerUrl;
  final DisplayText display;

  /// Fetches covers from the sites.
  final http.Client _http;

  final Map<String, (DateTime, NovelInfo)> _novelCache = {};
  final Map<String, Future<NovelInfo>> _inflight = {};

  Api({
    required this.db,
    required this.dataDir,
    required this.indexers,
    required this.engines,
    required this.runner,
    required this.follows,
    required this.upstream,
    required this.probes,
    required this.transfer,
    required this.health,
    this.bundle = false,
    this.appUpdate,
    this.readerPort,
    this.readerUrl,
    DisplayText? display,
    http.Client? client,
  }) : display = display ?? DisplayText(),
       _http = client ?? http.Client();

  static const _src = '<source|[a-z0-9]+>';

  /// At most 18 digits, so every id fits in an int; a longer one is an
  /// unknown path rather than a parse error.
  static const _id = '<id|\\d{1,18}>';

  /// [router] with request bodies that are not JSON answered as 400, ones
  /// over [maxJsonBodyBytes] as 413, and requests that another website sends
  /// refused when they change state or reach the API. API GETs are included because exports and ZIPs build
  /// large files; `/files` and `/opds` stay open to reader apps.
  Handler get handler {
    final r = router;
    return (req) async {
      if (_crossSite(req) &&
          (!_safeMethods.contains(req.method) ||
              req.url.path.startsWith('api/'))) {
        return _error(403, '只能從本程式的頁面操作');
      }
      try {
        return await r.call(req);
      } on _InvalidBody {
        return _error(400, '請求內容不是有效的 JSON');
      } on _BodyTooLarge {
        return _error(413, '請求內容太大');
      }
    };
  }

  /// The library files alone, for the read-only port.
  Handler get fileHandler {
    final r = Router()
      ..get('/files/$_id', _file)
      ..get('/files/$_id/cover', _fileCover);
    return r.call;
  }

  Router get router {
    final r = Router()
      ..get('/api/status', _status)
      ..put('/api/settings', _putSettings)
      ..get('/api/search', _search)
      ..get(
        '/api/covers/$_id',
        (Request q, String id) => _cover(q, bilinovel, id),
      )
      ..get('/api/covers/$_src/$_id', _cover)
      ..get(
        '/api/books/$_id',
        (Request q, String id) => _book(q, bilinovel, id),
      )
      ..get('/api/books/$_src/$_id', _book)
      ..post('/api/books/$_src/$_id/link', _linkBook)
      ..post('/api/books/$_src/$_id/volume-link', _linkVolumes)
      ..post('/api/books/$_src/$_id/probe', _startProbe)
      ..get('/api/books/$_src/$_id/probe', _probeStatus)
      ..post('/api/jobs', _createJob)
      ..get('/api/jobs', _listJobs)
      ..post('/api/jobs/clear', _clearJobs)
      ..post('/api/jobs/cancel-all', _cancelAllJobs)
      ..get('/api/app-update', _appUpdateStatus)
      ..post('/api/app-update/check', _appUpdateCheck)
      ..post('/api/app-update/download', _appUpdateDownload)
      ..post('/api/app-update/apply', _appUpdateApply)
      ..post('/api/app-update/auto', _appUpdateAuto)
      ..post('/api/jobs/pause-all', _pauseAllJobs)
      ..post('/api/jobs/resume-all', _resumeAllJobs)
      ..post('/api/jobs/reorder', _reorderJobs)
      ..post('/api/jobs/$_id/cancel', _cancelJob)
      ..post('/api/jobs/$_id/pause', _pauseJob)
      ..post('/api/jobs/$_id/resume', _resumeJob)
      ..post('/api/jobs/$_id/retry', _retryJob)
      ..delete('/api/jobs/$_id', _deleteJob)
      ..get('/api/jobs/$_id/log', _jobLog)
      ..get('/api/library', _library)
      ..delete('/api/library/$_id', _deleteDownload)
      ..post('/api/library/delete', _deleteDownloads)
      ..post('/api/library/convert', _convertDownloads)
      ..get('/api/library/zip', _zipDownloads)
      ..get('/api/library/location', _libraryLocation)
      ..post('/api/library/location', _moveLibrary)
      ..get('/files/$_id', _file)
      ..get('/files/$_id/cover', _fileCover)
      ..get('/api/export', _export)
      ..get('/api/import', (Request _) async => _json(await transfer.state()))
      ..post('/api/import', _stageImport)
      ..delete(
        '/api/import',
        (Request _) => _transfer(() async {
          transfer.cancel();
          return transfer.state();
        }),
      )
      ..post('/api/import/apply', (Request _) => _transfer(transfer.apply))
      ..post('/api/import/undo', (Request _) => _transfer(transfer.undo))
      ..get('/api/follows', _listFollows)
      ..post('/api/follows/check', _checkFollows)
      ..put('/api/follows/$_src/$_id', _putFollow)
      ..delete('/api/follows/$_src/$_id', _deleteFollow)
      ..post('/api/follows/$_src/$_id/ack', _ackFollow)
      ..all('/api/<ignored|.*>', (Request _) => _error(404, '找不到這個 API'));
    return r;
  }

  Future<NovelInfo> _lookup(String source, int id) {
    final lookup = Future(() => engines.require(source).info(id));
    probes.holdDuring(source, lookup);
    return lookup;
  }

  /// Book metadata through the source's engine, cached for an hour;
  /// concurrent requests share one fetch. Someone is waiting for it, so the
  /// source's background probing holds while it runs.
  Future<NovelInfo> novel(String source, int id, {bool fresh = false}) {
    final key = '$source:$id';
    final cached = _novelCache[key];
    if (!fresh &&
        cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(hours: 1)) {
      return Future.value(cached.$2);
    }
    return _inflight[key] ??= _lookup(source, id)
        .then((info) {
          _novelCache[key] = (DateTime.now(), info);
          return info;
        })
        // Block body on purpose: returning the removed future (this very
        // chain) from whenComplete would make it wait on itself forever.
        .whenComplete(() {
          _inflight.remove(key);
        });
  }

  // ---- status & settings ----

  Response _status(Request _) {
    final activeJobs = db
        .select(
          'SELECT COUNT(*) c FROM jobs '
          "WHERE status IN ('queued','running','paused')",
        )
        .first['c'];
    final followUpdates = db
        .select('SELECT COUNT(*) c FROM follows WHERE has_update = 1')
        .first['c'];
    return _json({
      'indexes': {
        for (final e in indexers.entries)
          e.key: {
            'label': sources[e.key]?.label ?? e.key,
            ...e.value.status.toJson(),
          },
      },
      'sources': {
        for (final s in engines.sources)
          if (sources[s] != null) s: sources[s]!.label,
      },
      'engines': [
        for (final e in engines.engines)
          {
            'id': e.manifest.id,
            'name': e.manifest.name,
            'sources': e.manifest.sources,
            'ref': e.manifest.upstreamRef,
          },
      ],
      'upstream': upstream.status(),
      // Always answered with 200: monitors judge the status code only and
      // would restart the service for a site outage, which a restart cannot
      // fix.
      'health': health.toJson(),
      'settings': settings(),
      'counts': {'activeJobs': activeJobs, 'followUpdates': followUpdates},
      'bundle': bundle,
      if (readerPort != null) 'readerPort': readerPort,
      if (readerUrl != null) 'readerUrl': readerUrl,
      if (bundle) 'library': runner.library.toJson(),
      if (appUpdate != null) 'appUpdate': appUpdate!.summary(),
    });
  }

  // ---- app update (Windows app window only) ----

  Response _appUpdateStatus(Request _) =>
      appUpdate == null ? _error(404, '找不到這個 API') : _json(appUpdate!.status());

  Future<Response> _appUpdateCheck(Request _) async {
    final u = appUpdate;
    if (u == null) return _error(404, '找不到這個 API');
    try {
      await u.check();
    } on AppUpdateException catch (e) {
      return _error(502, e.message);
    }
    return _json(u.status());
  }

  static const _safeMethods = {'GET', 'HEAD', 'OPTIONS'};

  /// Whether another website sent [req] from the user's browser. The server
  /// has no login, so any page the user opens could otherwise delete library
  /// files, change settings or restart the program through it. Browsers send
  /// `Sec-Fetch-Site` (`same-site` covers another port on the same host, so it
  /// is refused too); clients that send none, such as scripts and the Windows
  /// window's own calls, are let through.
  static bool _crossSite(Request req) {
    final site = req.headers['sec-fetch-site'];
    return site != null && site != 'same-origin' && site != 'none';
  }

  Response _appUpdateDownload(Request req) {
    final u = appUpdate;
    if (u == null) return _error(404, '找不到這個 API');
    try {
      u.startDownload();
    } on AppUpdateException catch (e) {
      return _error(409, e.message);
    }
    return _json(u.status());
  }

  Future<Response> _appUpdateApply(Request req) async {
    final u = appUpdate;
    if (u == null) return _error(404, '找不到這個 API');
    try {
      await u.apply();
    } on AppUpdateException catch (e) {
      return _error(409, e.message);
    }
    return _json(u.status());
  }

  Future<Response> _appUpdateAuto(Request req) async {
    final u = appUpdate;
    if (u == null) return _error(404, '找不到這個 API');
    final enabled = (await _body(req))['enabled'];
    if (enabled is! bool) return _error(400, '請指定是否自動檢查更新');
    u.autoCheck = enabled;
    return _json(u.status());
  }

  Map<String, Object> settings() {
    final stored = {
      for (final r in db.select(
        "SELECT key, value FROM kv WHERE key LIKE 'settings.%'",
      ))
        (r['key'] as String).substring(9): r['value'] as String,
    };
    return {
      for (final e in _boolSettings.entries)
        e.key: stored[e.key] == null ? e.value : stored[e.key] == 'true',
    };
  }

  Future<Response> _putSettings(Request req) async {
    final body = await _body(req);
    for (final key in _boolSettings.keys) {
      if (body[key] case final bool value) kvSet(db, 'settings.$key', '$value');
    }
    return _json(settings());
  }

  // ---- search & books ----

  Future<Response> _search(Request req) async {
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final ref = parseBookRef(q);
    if (ref != null) {
      return _json({'type': 'book', 'source': ref.source, 'id': ref.id});
    }
    if (q.isEmpty) return _json({'type': 'results', 'items': []});
    final normalized = (await normalizeAll([q])).single;
    final rows = searchBooks(db, normalized, limit: 100);
    // One result per work, listing every source that has it, as the book
    // page pairs them (manual links included), even when the other source's
    // title did not match the query. The work's best row supplies the shown
    // metadata, preferring the source with richer listings.
    final groups = <List<CatalogBook>>[];
    final seen = <String>{};
    for (final b in rows) {
      if (groups.length == 50) break;
      final source = b.source, id = b.id;
      if (!seen.add('$source:$id')) continue;
      final group = [b];
      final others = [
        for (final m in findMatches(db, source, id).values)
          if (seen.add('${m.book.source}:${m.book.id}')) m.book,
      ];
      group.addAll(booksByRef(db, others));
      groups.add(group);
    }
    CatalogBook lead(List<CatalogBook> g) =>
        g.firstWhere((b) => b.source == bilinovel, orElse: () => g.first);
    final tw = await display.lookup([
      for (final g in groups) ...[
        lead(g).title,
        lead(g).author,
        lead(g).status,
        ...lead(g).tags,
      ],
    ]);
    final items = [
      for (final g in groups)
        () {
          final b = lead(g);
          return {
            ...b.toJson(),
            'title': tw(b.title),
            'author': tw(b.author),
            'status': tw(b.status),
            'tags': [for (final t in b.tags) tw(t)],
            'cover': '/api/covers/${b.source}/${b.id}',
            'sources': [
              for (final x in g)
                {
                  'source': x.source,
                  'id': x.id,
                  'label': sources[x.source]?.label ?? x.source,
                  'blocked': x.blocked,
                },
            ],
          };
        }(),
    ];
    return _json({'type': 'results', 'items': items});
  }

  Future<Response> _book(Request req, String source, String id) async {
    if (engines.forSource(source) == null) {
      return _error(404, '不支援的來源：$source');
    }
    final bookId = int.parse(id);
    final fresh = req.url.queryParameters['fresh'] == '1';
    final NovelInfo info;
    try {
      info = await novel(source, bookId, fresh: fresh);
    } catch (e) {
      return _error(502, '無法取得書籍資料：${_short(e)}');
    }

    // The same work in other sources; one failing source only hides itself,
    // and one slow to answer is sent as pending rather than holding the page.
    final matches = {
      for (final e in findMatches(db, source, bookId).entries)
        if (engines.forSource(e.key) != null) e.key: e.value,
    };
    final settled = await settleWithin({
      for (final m in matches.values)
        m.book.source: novel(m.book.source, m.book.id, fresh: fresh),
    }, otherSourceWait);
    final others = settled.values;
    final otherErrors = {
      for (final e in settled.errors.entries) e.key: _short(e.value),
    };
    final all = {source: info, ...others};
    final aligned = await _align(source, all);
    final states = {
      for (final e in all.entries)
        e.key: volumeStates(db, e.key, e.value.id, e.value.volumes),
    };
    final quality = {
      for (final e in all.entries) e.key: _volumeQuality(e.key, e.value.id),
    };
    final byName = {
      for (final e in all.entries)
        e.key: {for (final v in e.value.volumes) v.name: v},
    };
    final probeViews = _probeViews(all);

    final follow = db.select(
      'SELECT * FROM follows WHERE source = ? AND book_id = ?',
      [source, bookId],
    );
    // bilinovel's page reads the last item of "字数|完结|已动画化", so prefer
    // the index's 完结/连载 and keep the page's value as a badge.
    final indexed = db.select(
      'SELECT status FROM books WHERE source = ? AND id = ?',
      [source, bookId],
    );
    final serial = indexed.isEmpty ? '' : indexed.first['status'] as String;
    final status = serialStatus(serial.isEmpty ? info.status : serial);
    final badges = [
      if (serialStatus(info.status) != status && info.status.isNotEmpty)
        info.status,
    ];
    final tw = await display.lookup([
      info.title,
      info.author,
      status,
      info.description,
      info.publisher,
      ...badges,
      ...info.tags,
      for (final i in all.values) ...[
        i.title,
        for (final v in i.volumes) v.name,
      ],
    ]);

    Map<String, Object?> cell(String s, String name) {
      final v = byName[s]![name]!;
      final st = states[s]![name]!;
      return {
        'name': v.name,
        // Withdrawn text: the page offers nothing to download here.
        'blocked': _volumeBlocked(all, probeViews, s, name),
        // Position in the source's own volume list.
        'index': all[s]!.volumes.indexOf(v),
        'label': tw(v.name),
        'chapterCount': v.chapterCount,
        'hasIllustrations': v.hasIllustrations,
        'downloaded': {'original': st.original, 'tw': st.tw},
        'updated': st.updated,
        'quality': quality[s]![name],
        'probe': probeViews[s]![name]?.toJson(),
      };
    }

    return _json({
      'source': source,
      'id': bookId,
      'title': tw(info.title),
      'rawTitle': info.title,
      'author': tw(info.author),
      'status': tw(status),
      'badges': [for (final b in badges) tw(b)],
      'tags': [for (final t in info.tags) tw(t)],
      'intro': tw(info.description ?? ''),
      'publisher': info.publisher == null ? null : tw(info.publisher!),
      'cover': '/api/covers/$source/$bookId',
      'sources': [
        _sourceJson(source, info, tw, null),
        for (final m in matches.values)
          {
            ..._sourceJson(m.book.source, others[m.book.source], tw, m),
            'error': ?otherErrors[m.book.source],
            if (others[m.book.source] == null) ...{
              'id': m.book.id,
              'url': sources[m.book.source]?.bookUrl(m.book.id),
            },
            if (others[m.book.source] == null &&
                otherErrors[m.book.source] == null)
              'pending': true,
          },
      ],
      // Manual volume corrections of this work, so the page can undo them.
      'volumeLinks': loadVolumeLinks(db, {
        for (final e in all.entries) e.key: e.value.id,
      }).length,
      'rows': [
        for (final row in aligned)
          {
            'key': row.key,
            'byPosition': row.byPosition,
            'manual': row.manual,
            'cells': {
              for (final e in row.names.entries) e.key: cell(e.key, e.value),
            },
            'preferred': preferredSource({
              for (final e in row.names.entries)
                e.key: (
                  hasIllustrations: byName[e.key]![e.value]!.hasIllustrations,
                  blocked: _volumeBlocked(all, probeViews, e.key, e.value),
                ),
            }, primary: source),
            'recommended': _recommend(
              row,
              all,
              probeViews,
              primary: source,
            ).toJson(),
          },
      ],
      'follow': follow.isEmpty
          ? null
          : {
              'autoDownload': follow.first['auto_download'] == 1,
              'traditional': follow.first['traditional'] == 1,
            },
      // Follow state of every source of the work, including those still
      // loading; the page follows works.
      'follows': {
        for (final (s, id) in [
          (source, bookId),
          for (final m in matches.values) (m.book.source, m.book.id),
        ])
          for (final f in db.select(
            'SELECT auto_download, traditional FROM follows '
            'WHERE source = ? AND book_id = ?',
            [s, id],
          ))
            s: {
              'id': id,
              'autoDownload': f['auto_download'] == 1,
              'traditional': f['traditional'] == 1,
            },
      },
    });
  }

  // ---- pre-download probe ----

  Future<Response> _startProbe(Request _, String source, String id) =>
      _probe(source, int.parse(id), start: true);

  Future<Response> _probeStatus(Request _, String source, String id) =>
      _probe(source, int.parse(id), start: false);

  /// Starts (or, polled, keeps alive) probing of the work shown on a book
  /// page and reports what is known so far.
  Future<Response> _probe(
    String source,
    int bookId, {
    required bool start,
  }) async {
    if (engines.forSource(source) == null) {
      return _error(404, '不支援的來源：$source');
    }
    final workId = '$source:$bookId';
    if (!start) probes.touch(workId);
    final Map<String, NovelInfo> all;
    try {
      all = await _workBooks(source, bookId);
    } catch (e) {
      return _error(502, '無法取得書籍資料：${_short(e)}');
    }
    if (start) probes.request(workId, all);
    final aligned = await _align(source, all);
    final views = _probeViews(all);
    final status = probes.status(workId);
    return _json({
      'running': status.running,
      'done': status.done,
      'total': status.total,
      'etaSeconds': status.etaSeconds,
      'pausedSeconds': status.pausedSeconds,
      'cells': {
        for (final e in views.entries)
          e.key: {for (final v in e.value.entries) v.key: v.value.toJson()},
      },
      'recommended': {
        for (final row in aligned)
          row.key: _recommend(row, all, views, primary: source).toJson(),
      },
    });
  }

  /// The volume table of a work, with its manual volume links applied.
  Future<List<AlignedVolume>> _align(
    String primary,
    Map<String, NovelInfo> books,
  ) => alignVolumes(
    primary: primary,
    volumes: {
      for (final e in books.entries)
        e.key: [for (final v in e.value.volumes) v.name],
    },
    titles: {for (final e in books.entries) e.key: e.value.title},
    links: loadVolumeLinks(db, {
      for (final e in books.entries) e.key: e.value.id,
    }),
  );

  /// Book ids of a work in every source, from the catalog alone.
  Map<String, int> _workIds(String source, int bookId) => {
    source: bookId,
    for (final m in findMatches(db, source, bookId).values)
      m.book.source: m.book.id,
  };

  /// Manually pairs two volumes, splits them (`linked: false`), or with
  /// `clear: true` drops the work's manual volume links.
  Future<Response> _linkVolumes(Request req, String source, String id) async {
    final body = await _body(req);
    final ids = _workIds(source, int.parse(id));
    if (body['clear'] == true) {
      return _json({'cleared': clearVolumeLinks(db, ids)});
    }
    BookVolume? ref(Object? v) {
      if (v is! Map) return null;
      final s = v['source'];
      final name = v['name'];
      final bookId = ids[s];
      if (s is! String || name is! String || name.isEmpty || bookId == null) {
        return null;
      }
      return (source: s, id: bookId, name: name);
    }

    final a = ref(body['a']);
    final b = ref(body['b']);
    if (a == null || b == null || a.source == b.source) {
      return _error(400, '請指定兩個不同來源的分卷');
    }
    setVolumeLink(db, a, b, linked: body['linked'] != false);
    return _json({'ok': true});
  }

  /// The book and the same work in every other source whose engine
  /// answers; a failing other source is left out.
  Future<Map<String, NovelInfo>> _workBooks(String source, int bookId) async {
    final result = {source: await novel(source, bookId)};
    await Future.wait([
      for (final m in findMatches(db, source, bookId).values)
        if (engines.forSource(m.book.source) != null)
          novel(m.book.source, m.book.id).then<void>((i) {
            result[m.book.source] = i;
          }, onError: (Object _) {}),
    ]);
    return result;
  }

  Map<String, Map<String, ProbeView>> _probeViews(
    Map<String, NovelInfo> books,
  ) => {
    for (final e in books.entries)
      e.key: probes.store.views(
        e.key,
        e.value.id,
        e.value.volumes,
        bookBlocked: e.value.blocked,
        pending: probes.pending(e.key, e.value.id),
      ),
  };

  static Recommendation _recommend(
    AlignedVolume row,
    Map<String, NovelInfo> books,
    Map<String, Map<String, ProbeView>> views, {
    required String primary,
  }) => recommendSource({
    for (final e in row.names.entries)
      e.key: (
        probe: views[e.key]?[e.value],
        hasIllustrations:
            books[e.key]!.volumes
                .where((v) => v.name == e.value)
                .firstOrNull
                ?.hasIllustrations ??
            false,
        blocked: _volumeBlocked(books, views, e.key, e.value),
      ),
  }, primary: primary);

  /// A volume is withdrawn when its whole book is, or when its probe found
  /// the site's copyright notice in place of the text.
  static bool _volumeBlocked(
    Map<String, NovelInfo> books,
    Map<String, Map<String, ProbeView>> views,
    String source,
    String volume,
  ) => books[source]!.blocked || (views[source]?[volume]?.blocked ?? false);

  Map<String, Object?> _sourceJson(
    String source,
    NovelInfo? info,
    String Function(String) tw,
    WorkMatch? match,
  ) => {
    'source': source,
    'label': sources[source]?.label ?? source,
    'id': info?.id,
    'title': info == null ? null : tw(info.title),
    'blocked': info?.blocked ?? false,
    'url': info == null ? null : sources[source]?.bookUrl(info.id),
    'match': match?.kind.name,
  };

  Future<Response> _linkBook(Request req, String source, String id) async {
    final body = await _body(req);
    final other = parseBookRef('${body['url'] ?? ''}');
    final otherSource = other?.source ?? _stringOf(body['otherSource']);
    final otherId = other?.id ?? _intOf(body['otherId']);
    if (otherSource == null || otherId == null || otherSource == source) {
      return _error(400, '請提供另一個來源的書籍網址');
    }
    setWorkLink(
      db,
      (source: source, id: int.parse(id)),
      (source: otherSource, id: otherId),
      linked: body['linked'] != false,
    );
    return _json({'ok': true});
  }

  Future<Response> _cover(Request req, String source, String id) async {
    final bookId = int.parse(id);
    final file = File(
      p.join(dataDir, 'cache', 'covers', '$source-$bookId.img'),
    );
    if (!file.existsSync()) {
      var url = _bookCoverUrl(source, bookId);
      if (url == null || url.isEmpty) {
        url = _novelCache['$source:$bookId']?.$2.coverUrl;
      }
      if (url == null || url.isEmpty) return Response.notFound(null);
      try {
        final res = await _fetchCover(
          source,
          Uri.parse(url),
        ).timeout(const Duration(seconds: 20));
        // A site may answer 200 with an error or anti-bot page; caching it
        // would show a broken cover for good.
        final type = res?.headers['content-type'] ?? '';
        if (res == null ||
            res.statusCode != 200 ||
            res.bodyBytes.isEmpty ||
            sniffImage(res.bodyBytes) == null &&
                !type.toLowerCase().startsWith('image/')) {
          return Response.notFound(null);
        }
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(res.bodyBytes);
      } catch (e) {
        stderr.writeln('cover of $source/$bookId not fetched: $e');
        return Response.notFound(null);
      }
    }
    final bytes = file.readAsBytesSync();
    return Response.ok(
      bytes,
      headers: {
        'Content-Type': _imageType(bytes),
        'Cache-Control': 'public, max-age=604800',
      },
    );
  }

  /// Fetches the cover at [url], or returns null when the address is not
  /// on [source]'s own site. The address comes from site data (a catalog
  /// page, an engine's answer), so without this check a tampered page could
  /// make the server request any address it can reach, such as one on the
  /// local network. Redirects are followed by hand for the same reason:
  /// each target is checked before it is requested.
  Future<http.Response?> _fetchCover(String source, Uri url) async {
    final site = sources[source];
    for (var hop = 0; hop <= _maxCoverRedirects; hop++) {
      if (site == null ||
          !(url.isScheme('http') || url.isScheme('https')) ||
          !site.serves(url.host)) {
        stderr.writeln('cover of $source refused: $url is not on its site');
        return null;
      }
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers.addAll({
          'Referer': site.referer,
          'User-Agent': mobileUserAgent,
        });
      final res = await http.Response.fromStream(await _http.send(request));
      final location = res.headers['location'];
      if (!const {301, 302, 303, 307, 308}.contains(res.statusCode) ||
          location == null) {
        return res;
      }
      url = url.resolve(location);
    }
    return null;
  }

  String? _bookCoverUrl(String source, int id) {
    final rows = db.select(
      'SELECT cover_url FROM books WHERE source = ? AND id = ?',
      [source, id],
    );
    return rows.isEmpty ? null : rows.first['cover_url'] as String;
  }

  // ---- jobs ----

  /// Refuses new jobs while an import replaces the jobs table; the queue
  /// itself waits too, but a job added now would be lost with the old rows.
  Response? _importRunning() =>
      transfer.working ? _error(409, '正在匯入資料，請等它完成後再新增下載') : null;

  Future<Response> _createJob(Request req) async {
    if (_importRunning() case final refused?) return refused;
    final body = await _body(req);
    final source = _stringOf(body['source']) ?? bilinovel;
    final bookId = _intOf(body['bookId']);
    final volumes = switch (body['volumes']) {
      final List list => list.whereType<String>().toList(),
      _ => null,
    };
    if (engines.forSource(source) == null) {
      return _error(400, '不支援的來源：$source');
    }
    if (bookId == null || volumes == null || volumes.isEmpty) {
      return _error(400, '請選擇至少一卷');
    }
    NovelInfo? info;
    try {
      info = await novel(source, bookId);
    } catch (_) {
      // The job reports a site that cannot be reached; it may recover.
    }
    if (info?.blocked ?? false) {
      final label = sources[source]?.label ?? source;
      return _error(400, '這本書在$label已下架，沒有內容可以下載');
    }
    var title = _stringOf(body['bookTitle']);
    if (title == null || title.isEmpty) title = info?.title ?? '書號 $bookId';
    final id = runner.enqueue(
      NewJob(
        source: source,
        bookId: bookId,
        bookTitle: title,
        volumes: volumes,
        merge: body['merge'] == true && volumes.length > 1,
        traditional: body['traditional'] != false,
      ),
    );
    final row = db.select('SELECT * FROM jobs WHERE id = ?', [id]).first;
    final tw = await display.lookup([title, ...volumes]);
    return _json(_jobJson(row, tw));
  }

  Future<Response> _listJobs(Request _) async {
    final active = db.select(
      "SELECT * FROM jobs WHERE status IN ('running','queued','paused') "
      "ORDER BY status = 'running' DESC, queue_pos, id",
    );
    final finished = db.select(
      "SELECT * FROM jobs WHERE status NOT IN ('running','queued','paused') "
      'ORDER BY id DESC LIMIT 50',
    );
    final rows = [...active, ...finished];
    final tw = await display.lookup([
      for (final r in rows) ...[
        r['book_title'] as String?,
        r['current_label'] as String?,
        ...(jsonDecode(r['volumes_json'] as String) as List).cast<String>(),
      ],
    ]);
    return _json({
      'jobs': [for (final r in rows) _jobJson(r, tw)],
      'queuePaused': runner.queuePaused,
    });
  }

  Map<String, Object?> _jobJson(Row r, String Function(String) tw) {
    final files = db.select(
      'SELECT MIN(id) id, variant FROM downloads WHERE job_id = ? GROUP BY file_path',
      [r['id']],
    );
    return {
      'id': r['id'],
      'source': r['source'],
      'sourceLabel': sources[r['source']]?.label ?? r['source'],
      'bookId': r['book_id'],
      'bookTitle': _tw(tw, r['book_title']),
      'volumes': [
        for (final v in jsonDecode(r['volumes_json'] as String) as List)
          tw(v as String),
      ],
      'merge': r['merge'] == 1,
      'traditional': r['traditional'] == 1,
      'origin': r['origin'],
      'status': r['status'],
      'progressDone': r['progress_done'],
      'progressBase': r['progress_base'],
      'progressTotal': r['progress_total'],
      'currentLabel': _tw(tw, r['current_label']),
      'message': r['message'],
      'missingImages': r['missing_images'],
      'createdAt': r['created_at'],
      'startedAt': r['started_at'],
      'finishedAt': r['finished_at'],
      'downloadIds': [for (final f in files) f['id']],
    };
  }

  Future<Response> _clearJobs(Request req) async {
    final body = await _body(req);
    final statuses = switch (body['statuses']) {
      final List list => list.whereType<String>().toSet(),
      _ => null,
    };
    if (statuses == null || statuses.isEmpty) {
      return _error(400, '請指定要清除的狀態');
    }
    return _json({'deleted': runner.clearFinished(statuses)});
  }

  Future<Response> _reorderJobs(Request req) async {
    final ids = (await _body(req))['ids'];
    if (ids is! List || ids.any((i) => i is! int)) {
      return _error(400, '請提供任務順序');
    }
    runner.reorder(ids.cast<int>());
    return _json({'ok': true});
  }

  Response _cancelAllJobs(Request _) =>
      _json({'cancelled': runner.cancelAll()});

  Response _pauseAllJobs(Request _) {
    runner.pauseQueue();
    return _json({'queuePaused': true});
  }

  Response _resumeAllJobs(Request _) =>
      _json({'resumed': runner.resumeAll(), 'queuePaused': false});

  Future<Response> _retryJob(Request _, String id) async {
    if (_importRunning() case final refused?) return refused;
    final job = runner.retryOf(int.parse(id));
    if (job == null) return _error(409, '這個任務沒有需要重試的分卷');
    final newId = runner.enqueue(job);
    final row = db.select('SELECT * FROM jobs WHERE id = ?', [newId]).first;
    final tw = await display.lookup([job.bookTitle, ...job.volumes]);
    return _json(_jobJson(row, tw));
  }

  Response _cancelJob(Request _, String id) => runner.cancel(int.parse(id))
      ? _json({'ok': true})
      : _error(409, '這個任務已經結束');

  Response _pauseJob(Request _, String id) => runner.pause(int.parse(id))
      ? _json({'ok': true})
      : _error(409, '只能暫停排隊中或下載中的任務');

  Response _resumeJob(Request _, String id) => runner.resumeJob(int.parse(id))
      ? _json({'ok': true})
      : _error(409, '這個任務沒有暫停');

  Response _deleteJob(Request _, String id) => runner.delete(int.parse(id))
      ? _json({'ok': true})
      : _error(409, '只能刪除已結束的任務');

  Response _jobLog(Request _, String id) {
    final file = File(runner.logPath(int.parse(id)));
    final text = file.existsSync() ? file.readAsStringSync() : '（沒有記錄）';
    return Response.ok(
      text,
      headers: {'Content-Type': 'text/plain; charset=utf-8'},
    );
  }

  // ---- library ----

  Future<Response> _library(Request _) async => _json({
    'books': [for (final b in await libraryBooks()) b.toJson()],
  });

  /// The library as one entry per book folder, newest files first. Names
  /// read from the sites are shown in Traditional script unless
  /// [traditional] is false, which keeps them as the sites wrote them
  /// (Simplified) for the 简体 library.
  Future<List<LibraryBook>> libraryBooks({bool traditional = true}) async {
    final rows = db.select(
      'SELECT MIN(id) id, source, book_id, book_title, file_path, variant, '
      'merged, file_size, MAX(created_at) created_at, MAX(editions) editions, '
      'MAX(edition_inferred) edition_inferred, MAX(sources) sources, MAX(images) images, '
      'MAX(missing_images) missing_images, '
      "GROUP_CONCAT(volume_name, '\u0001') volumes "
      'FROM downloads GROUP BY file_path ORDER BY created_at DESC',
    );
    // Books removed from the site index have no author; they still list.
    final authors = {
      for (final r in db.select(
        'SELECT source, id, author FROM books WHERE (source, id) IN '
        '(SELECT DISTINCT source, book_id FROM downloads)',
      ))
        '${r['source']}:${r['id']}': r['author'] as String,
    };
    final tw = traditional
        ? await display.lookup([
            ...authors.values,
            for (final r in rows) ...[
              r['book_title'] as String?,
              ...(r['volumes'] as String).split('\u0001'),
            ],
          ])
        : (String s) => s;
    // One entry per book folder of a script root: volumes of one work
    // downloaded from different sources share it.
    final books = <String, LibraryBook>{};
    for (final r in rows) {
      final path = r['file_path'] as String;
      final source = r['source'] as String;
      final parts = p.posix.split(path);
      final key = p.posix.joinAll(parts.take(parts.length - 1));
      final ref = '$source:${r['book_id']}';
      final book = books.putIfAbsent(
        key,
        () => LibraryBook(
          key: key,
          script: r['variant'] as String,
          source: source,
          bookId: r['book_id'] as int,
          bookTitle: bookFolderOf(path),
          refs: [],
          author: _tw(tw, authors[ref]),
          files: [],
        ),
      );
      if (!book.refs.contains(ref)) book.refs.add(ref);
      book.files.add(
        LibraryFile(
          id: r['id'] as int,
          source: source,
          sourceLabel: sources[source]?.label ?? source,
          volumes: [
            for (final v in (r['volumes'] as String).split('\u0001')) tw(v),
          ],
          variant: r['variant'] as String,
          merged: r['merged'] == 1,
          size: r['file_size'] as int,
          createdAt: r['created_at'] as String,
          quality: _qualityJson(r),
          name: p.posix.basenameWithoutExtension(path),
          path: path,
        ),
      );
    }
    return books.values.toList();
  }

  /// Quality of the newest analysed single-volume file of each volume; a
  /// merged file's numbers cover the whole book, so they are left out.
  Map<String, Map<String, Object?>> _volumeQuality(String source, int bookId) {
    final result = <String, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT volume_name, editions, edition_inferred, sources, images, '
      'missing_images FROM downloads WHERE source = ? AND book_id = ? '
      'AND merged = 0 '
      'AND images IS NOT NULL '
      'ORDER BY created_at DESC, id DESC',
      [source, bookId],
    )) {
      result.putIfAbsent(r['volume_name'] as String, () => _qualityJson(r)!);
    }
    return result;
  }

  /// Null when the file has not been analysed yet.
  static Map<String, Object?>? _qualityJson(Row r) {
    if (r['images'] == null) return null;
    return {
      'editions': [
        for (final e in parseEditions(r['editions'] as String)) e.code,
      ],
      // Inferred from a fan translator's credit, not named by the file.
      'editionInferred': r['edition_inferred'] == 1,
      'sources': decodeSources(r['sources'] as String?),
      'images': r['images'],
      'missingImages': r['missing_images'] ?? 0,
    };
  }

  /// The library file at [rel], a stored path, or null when the path leads
  /// out of the library folder. Imports refuse such rows; this keeps one
  /// that got into the database another way from reaching other files.
  File? _libraryFile(String rel) {
    final root = p.normalize(p.absolute(runner.libraryDir));
    final path = p.normalize(p.join(root, rel));
    return p.isWithin(root, path) ? File(path) : null;
  }

  String? _downloadPath(int id) {
    final rows = db.select('SELECT file_path FROM downloads WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : rows.first['file_path'] as String;
  }

  /// Deleting or converting while the files move, or while their drive is
  /// away, would leave records and files apart.
  Response? _libraryNotReady() {
    final library = runner.library;
    if (library.moving) return _error(409, '書庫正在搬移，請等它完成後再試');
    if (!library.available) return _error(409, '書庫位置無法使用，請先接上它所在的磁碟');
    return null;
  }

  Response _libraryLocation(Request _) =>
      bundle ? _json(runner.library.toJson()) : _error(404, '找不到這個 API');

  Future<Response> _moveLibrary(Request req) async {
    if (!bundle) return _error(404, '找不到這個 API');
    final dir = (await _body(req))['dir'];
    if (dir is! String) return _error(400, '請選擇資料夾');
    try {
      runner.library.moveTo(
        dir,
        db: db,
        busy: () => runner.busy || transfer.working,
      );
    } on LibraryMoveException catch (e) {
      return _error(e.conflict ? 409 : 400, e.message);
    }
    return _json(runner.library.toJson());
  }

  Response _deleteDownload(Request _, String id) {
    if (_libraryNotReady() case final refused?) return refused;
    final rel = _downloadPath(int.parse(id));
    if (rel == null) return _error(404, '找不到這個檔案');
    _removeDownload(rel);
    return _json({'ok': true});
  }

  Future<Response> _deleteDownloads(Request req) async {
    if (_libraryNotReady() case final refused?) return refused;
    final ids = _ids((await _body(req))['ids']);
    if (ids.isEmpty) return _error(400, '請選擇要刪除的檔案');
    var deleted = 0;
    for (final id in ids) {
      final rel = _downloadPath(id);
      if (rel == null) continue;
      _removeDownload(rel);
      deleted++;
    }
    return _json({'deleted': deleted});
  }

  /// Creates copies of the selected files in the other script.
  Future<Response> _convertDownloads(Request req) async {
    if (_libraryNotReady() case final refused?) return refused;
    final body = await _body(req);
    final ids = _ids(body['ids']);
    final script = Script.fromVariant('${body['variant']}');
    if (ids.isEmpty || script == null) return _error(400, '請選擇要轉換的檔案');
    try {
      final created = await convertLibraryFiles(
        db,
        runner.libraryDir,
        [
          for (final id in ids)
            if (_downloadPath(id) case final rel?
                when _libraryFile(rel) != null)
              rel,
        ],
        script,
        sourceLabel: (s) => sources[s]?.label ?? s,
      );
      return _json({'created': created});
    } catch (e) {
      return _error(500, '轉換失敗：${_short(e)}');
    }
  }

  void _removeDownload(String rel) {
    if (_libraryFile(rel) case final file?) {
      if (file.existsSync()) file.deleteSync();
      final dir = file.parent;
      if (dir.existsSync() && dir.listSync().isEmpty) dir.deleteSync();
    }
    db.execute('DELETE FROM downloads WHERE file_path = ?', [rel]);
  }

  /// Bundles the selected EPUBs (stored, since EPUBs are already compressed)
  /// into a temporary ZIP that is deleted once it has been streamed.
  Future<Response> _zipDownloads(Request req) async {
    final ids = _ids((req.url.queryParameters['ids'] ?? '').split(','));
    final paths = {
      for (final id in ids) ?_downloadPath(id),
    }.where((rel) => _libraryFile(rel)?.existsSync() ?? false).toList();
    if (paths.isEmpty) return _error(404, '找不到選取的檔案');
    final tmpDir = Directory(p.join(dataDir, 'cache', 'zip'))
      ..createSync(recursive: true);
    // Leftovers from interrupted downloads.
    final stale = DateTime.now().subtract(const Duration(hours: 1));
    for (final f in tmpDir.listSync().whereType<File>()) {
      if (f.statSync().modified.isBefore(stale)) f.deleteSync();
    }
    final zipPath = p.join(
      tmpDir.path,
      '${DateTime.now().microsecondsSinceEpoch}.zip',
    );
    final encoder = ZipFileEncoder()
      ..create(zipPath, level: ZipFileEncoder.store);
    final names = zipEntryNames(paths);
    try {
      for (final rel in paths) {
        await encoder.addFile(_libraryFile(rel)!, names[rel]);
      }
    } finally {
      await encoder.close();
    }
    final zip = File(zipPath);
    final books = paths.map(bookFolderOf).toSet();
    final name = books.length == 1 ? '${books.single}.zip' : '輕小說.zip';
    return _sendTemporaryZip(zip, name);
  }

  /// Streams a temporary archive and deletes it once sent; [fallback] is
  /// the ASCII name for clients that ignore the UTF-8 one.
  Response _sendTemporaryZip(
    File zip,
    String name, {
    String fallback = 'books.zip',
  }) {
    return Response.ok(
      _readThenDelete(zip),
      headers: {
        'Content-Type': 'application/zip',
        'Content-Length': '${zip.lengthSync()}',
        'Content-Disposition':
            "attachment; filename=\"$fallback\"; filename*=UTF-8''${Uri.encodeComponent(name)}",
      },
    );
  }

  Future<Response> _export(Request req) async {
    final files = req.url.queryParameters['files'] == '1';
    final zip = await transfer.export(files: files);
    final day = DateTime.now().toIso8601String().substring(0, 10);
    final kind = files ? '書庫' : '資料';
    return _sendTemporaryZip(
      zip,
      'lightnovel-epub-hub-$kind-$day.zip',
      fallback: 'lightnovel-epub-hub-$day.zip',
    );
  }

  Future<Response> _stageImport(Request req) {
    // Refused before any of it is read when the client states the size; an
    // upload that does not is counted as it arrives.
    final limit = transfer.maxUploadBytes;
    final stated = req.contentLength;
    if (limit != null && stated != null && stated > limit) {
      return Future.value(_error(413, uploadTooLargeMessage(limit)));
    }
    return _transfer(() => transfer.stage(req.read()));
  }

  /// Runs an import step; its refusals are the user's to read.
  Future<Response> _transfer(
    Future<Map<String, Object?>> Function() step,
  ) async {
    try {
      return _json(await step());
    } on TransferException catch (e) {
      return _error(
        e.tooLarge
            ? 413
            : e.conflict
            ? 409
            : 400,
        e.message,
      );
    }
  }

  Response _file(Request _, String id) {
    final rel = _downloadPath(int.parse(id));
    final file = rel == null ? null : _libraryFile(rel);
    if (file == null || !file.existsSync()) return _error(404, '找不到這個檔案');
    final name = p.posix.basename(rel!);
    return Response.ok(
      file.openRead(),
      headers: {
        'Content-Type': 'application/epub+zip',
        'Content-Length': '${file.lengthSync()}',
        'Content-Disposition':
            "attachment; filename=\"book.epub\"; filename*=UTF-8''${Uri.encodeComponent(name)}",
      },
    );
  }

  /// The cover embedded in one file, so each volume shows its own; the
  /// work's cover from the site when the file has none.
  Future<Response> _fileCover(Request _, String id) async {
    final rows = db.select(
      'SELECT source, book_id, file_path FROM downloads WHERE id = ?',
      [int.parse(id)],
    );
    if (rows.isEmpty) return _error(404, '找不到這個檔案');
    final row = rows.first;
    final path = _libraryFile(row['file_path'] as String)?.path;
    // Reading the archive directory of a large file takes a moment; keep it
    // off the isolate that serves every other request.
    final bytes = path != null && File(path).existsSync()
        ? await Isolate.run(() => epubCover(path))
        : null;
    if (bytes == null || bytes.isEmpty) {
      return Response.found('/api/covers/${row['source']}/${row['book_id']}');
    }
    return Response.ok(
      bytes,
      headers: {
        'Content-Type': _imageType(bytes),
        'Cache-Control': 'public, max-age=86400',
      },
    );
  }

  // ---- follows ----

  Future<Response> _listFollows(Request _) async {
    final rows = db.select(
      'SELECT * FROM follows ORDER BY has_update DESC, book_title, source',
    );
    final found = [for (final r in rows) _followVolumes(r)];
    final tw = await display.lookup([
      for (var i = 0; i < rows.length; i++) ...[
        rows[i]['book_title'] as String?,
        ...found[i].added,
        ...found[i].changed,
      ],
    ]);
    return _json({
      'checking': follows.isRunning,
      'checkDone': follows.progress.done,
      'checkTotal': follows.progress.total,
      'follows': [
        for (final (i, r) in rows.indexed)
          {
            'source': r['source'],
            'sourceLabel': sources[r['source']]?.label ?? r['source'],
            'bookId': r['book_id'],
            // Untouched, to group the sources of one work and to send back.
            'rawTitle': r['book_title'],
            'bookTitle': _tw(tw, r['book_title']),
            'cover': '/api/covers/${r['source']}/${r['book_id']}',
            'autoDownload': r['auto_download'] == 1,
            'traditional': r['traditional'] == 1,
            'hasUpdate': r['has_update'] == 1,
            'newVolumes': [for (final v in found[i].added) tw(v)],
            'changedVolumes': [for (final v in found[i].changed) tw(v)],
            'error': (r['check_error'] as String).isEmpty
                ? null
                : r['check_error'],
            'lastCheckedAt': r['last_checked_at'],
          },
      ],
    });
  }

  Response _checkFollows(Request _) {
    unawaited(follows.checkAll());
    return _json({'ok': true});
  }

  Future<Response> _putFollow(Request req, String source, String id) async {
    if (engines.forSource(source) == null) {
      return _error(404, '不支援的來源：$source');
    }
    final bookId = int.parse(id);
    final body = await _body(req);
    var title = _stringOf(body['bookTitle']);
    if (title == null || title.isEmpty) {
      try {
        title = (await novel(source, bookId)).title;
      } catch (_) {
        title = '書號 $bookId';
      }
    }
    db.execute(
      'INSERT INTO follows (source, book_id, book_title, auto_download, '
      'traditional) VALUES (?, ?, ?, ?, ?) ON CONFLICT(source, book_id) DO '
      'UPDATE SET auto_download = excluded.auto_download, '
      'traditional = excluded.traditional, book_title = excluded.book_title',
      [
        source,
        bookId,
        title,
        body['autoDownload'] == true ? 1 : 0,
        body['traditional'] != false ? 1 : 0,
      ],
    );
    return _json({
      'autoDownload': body['autoDownload'] == true,
      'traditional': body['traditional'] != false,
    });
  }

  Response _deleteFollow(Request _, String source, String id) {
    db.execute('DELETE FROM follows WHERE source = ? AND book_id = ?', [
      source,
      int.parse(id),
    ]);
    return _json({'ok': true});
  }

  /// New and changed volumes of a follow.
  static ({List<String> added, List<String> changed}) _followVolumes(Row r) => (
    added: (jsonDecode(r['new_volumes'] as String) as List).cast<String>(),
    changed: (jsonDecode(r['changed_volumes'] as String) as List)
        .cast<String>(),
  );

  Response _ackFollow(Request _, String source, String id) {
    db.execute(
      "UPDATE follows SET has_update = 0, update_summary = '', "
      "new_volumes = '[]', changed_volumes = '[]' "
      'WHERE source = ? AND book_id = ?',
      [source, int.parse(id)],
    );
    return _json({'ok': true});
  }
}

/// [file]'s bytes, read only as fast as the client takes them (an export
/// with the library can be gigabytes), then the file is deleted. A client
/// that disconnects cancels the stream, which deletes it too; a file still
/// open on Windows at that moment is left to the hourly sweep of stale
/// archives.
Stream<List<int>> _readThenDelete(File file) async* {
  try {
    yield* file.openRead();
  } finally {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException catch (e) {
      stderr.writeln('cannot delete ${file.path}: $e');
    }
  }
}

int? _intOf(Object? v) => v is int ? v : int.tryParse('${v ?? ''}');

String? _stringOf(Object? v) => v is String ? v : null;

List<int> _ids(Object? raw) => [
  if (raw is List)
    for (final v in raw)
      if (v is int) v else if (int.tryParse('$v') case final int id) id,
];

String? _tw(String Function(String) tw, Object? text) =>
    text is String ? tw(text) : null;

Response _json(Object? data, {int status = 200}) => Response(
  status,
  body: jsonEncode(data),
  headers: {'Content-Type': 'application/json; charset=utf-8'},
);

Response _error(int status, String message) =>
    _json({'error': message}, status: status);

/// A request body that is not JSON; [Api.handler] answers it with a 400.
class _InvalidBody implements Exception {
  const _InvalidBody();
}

/// A request body over [maxJsonBodyBytes]; [Api.handler] answers it with a
/// 413.
class _BodyTooLarge implements Exception {
  const _BodyTooLarge();
}

Future<Map<String, Object?>> _body(Request req) async {
  if ((req.contentLength ?? 0) > maxJsonBodyBytes) throw const _BodyTooLarge();
  // Counted as it arrives: a chunked body states no length.
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in req.read()) {
    if (bytes.length + chunk.length > maxJsonBodyBytes) {
      throw const _BodyTooLarge();
    }
    bytes.add(chunk);
  }
  if (bytes.isEmpty) return {};
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
  } on FormatException {
    throw const _InvalidBody();
  }
  return decoded is Map<String, Object?> ? decoded : {};
}

/// An error's message for the user, cut to a length that fits a notice.
String _short(Object e) {
  final s = errorText(e);
  return s.length > 200 ? '${s.substring(0, 200)}…' : s;
}

String _imageType(List<int> b) => sniffImage(b) ?? 'image/jpeg';
