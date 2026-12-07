import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';

import '../catalog/book_ref.dart';
import '../catalog/indexer.dart';
import '../catalog/normalize.dart';
import '../catalog/search.dart';
import '../epub/quality.dart';
import '../follow/follow_checker.dart';
import '../jobs/job_runner.dart';
import '../library/zip_names.dart';
import '../text/display_text.dart';
import '../update/upstream_check.dart';
import '../upstream/adapter.dart';

const _settingsDefaults = {'defaultMerge': false};

/// JSON API consumed by web/app.js; see .plan task 00 for the contract.
class Api {
  final Database db;
  final String dataDir;
  final CatalogIndexer indexer;
  final JobRunner runner;
  final FollowChecker follows;
  final UpstreamCheck upstream;
  final Future<NovelInfo> Function(int bookId) fetchNovel;
  final DisplayText display;
  final http.Client _http = http.Client();

  final Map<int, (DateTime, NovelInfo)> _novelCache = {};
  final Map<int, Future<NovelInfo>> _inflight = {};

  Api({
    required this.db,
    required this.dataDir,
    required this.indexer,
    required this.runner,
    required this.follows,
    required this.upstream,
    required this.fetchNovel,
    DisplayText? display,
  }) : display = display ?? DisplayText();

  Router get router {
    final r = Router()
      ..get('/api/status', _status)
      ..put('/api/settings', _putSettings)
      ..get('/api/search', _search)
      ..get('/api/covers/<id|\\d+>', _cover)
      ..get('/api/books/<id|\\d+>', _book)
      ..post('/api/jobs', _createJob)
      ..get('/api/jobs', _listJobs)
      ..post('/api/jobs/clear', _clearJobs)
      ..post('/api/jobs/cancel-all', _cancelAllJobs)
      ..post('/api/jobs/reorder', _reorderJobs)
      ..post('/api/jobs/<id|\\d+>/cancel', _cancelJob)
      ..post('/api/jobs/<id|\\d+>/retry', _retryJob)
      ..delete('/api/jobs/<id|\\d+>', _deleteJob)
      ..get('/api/jobs/<id|\\d+>/log', _jobLog)
      ..get('/api/library', _library)
      ..delete('/api/library/<id|\\d+>', _deleteDownload)
      ..post('/api/library/delete', _deleteDownloads)
      ..get('/api/library/zip', _zipDownloads)
      ..get('/files/<id|\\d+>', _file)
      ..get('/api/follows', _listFollows)
      ..post('/api/follows/check', _checkFollows)
      ..put('/api/follows/<id|\\d+>', _putFollow)
      ..delete('/api/follows/<id|\\d+>', _deleteFollow)
      ..post('/api/follows/<id|\\d+>/ack', _ackFollow)
      ..all('/api/<ignored|.*>', (Request _) => _error(404, '找不到這個 API'));
    return r;
  }

  /// Cached book metadata; concurrent requests share one fetch.
  Future<NovelInfo> novel(int id, {bool fresh = false}) {
    final cached = _novelCache[id];
    if (!fresh &&
        cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(hours: 1)) {
      return Future.value(cached.$2);
    }
    return _inflight[id] ??= fetchNovel(id)
        .then((info) {
          _novelCache[id] = (DateTime.now(), info);
          return info;
        })
        // Block body on purpose: returning the removed future (this very
        // chain) from whenComplete would make it wait on itself forever.
        .whenComplete(() {
          _inflight.remove(id);
        });
  }

  // ---- status & settings ----

  Response _status(Request _) {
    final activeJobs = db
        .select(
          "SELECT COUNT(*) c FROM jobs WHERE status IN ('queued','running')",
        )
        .first['c'];
    final followUpdates = db
        .select('SELECT COUNT(*) c FROM follows WHERE has_update = 1')
        .first['c'];
    return _json({
      'index': indexer.status.toJson(),
      'upstream': upstream.status(),
      'settings': settings(),
      'counts': {'activeJobs': activeJobs, 'followUpdates': followUpdates},
    });
  }

  Map<String, bool> settings() {
    final rows = db.select(
      "SELECT key, value FROM kv WHERE key LIKE 'settings.%'",
    );
    final stored = {
      for (final r in rows)
        (r['key'] as String).substring(9): r['value'] == 'true',
    };
    return {
      for (final e in _settingsDefaults.entries)
        e.key: stored[e.key] ?? e.value,
    };
  }

  Future<Response> _putSettings(Request req) async {
    final body = await _body(req);
    for (final key in _settingsDefaults.keys) {
      final value = body[key];
      if (value is bool) {
        db.execute('INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)', [
          'settings.$key',
          '$value',
        ]);
      }
    }
    return _json(settings());
  }

  // ---- search & books ----

  Future<Response> _search(Request req) async {
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final ref = parseBookRef(q);
    if (ref != null) return _json({'type': 'book', 'id': ref});
    if (q.isEmpty) return _json({'type': 'results', 'items': []});
    final normalized = (await normalizeAll([q])).single;
    final books = searchBooks(db, normalized);
    final tw = await display.lookup([
      for (final b in books) ...[
        b['title'] as String?,
        b['author'] as String?,
        b['status'] as String?,
        ...(b['tags'] as List).cast<String>(),
      ],
    ]);
    final items = [
      for (final b in books)
        {
          ...b,
          'title': _tw(tw, b['title']),
          'author': _tw(tw, b['author']),
          'status': _tw(tw, b['status']),
          'tags': [for (final t in (b['tags'] as List).cast<String>()) tw(t)],
          'cover': '/api/covers/${b['id']}',
        },
    ];
    return _json({'type': 'results', 'items': items});
  }

  Future<Response> _book(Request req, String id) async {
    final bookId = int.parse(id);
    final NovelInfo info;
    try {
      info = await novel(
        bookId,
        fresh: req.url.queryParameters['fresh'] == '1',
      );
    } catch (e) {
      return _error(502, '無法取得書籍資料：${_short(e)}');
    }
    final states = volumeStates(db, bookId, info.volumes);
    final quality = _volumeQuality(bookId);
    final follow = db.select('SELECT * FROM follows WHERE book_id = ?', [
      bookId,
    ]);
    // Upstream reads the last item of "字数|完结|已动画化", so prefer the
    // index's 完结/连载 and keep upstream's value as a badge when it differs.
    final indexed = db.select('SELECT status FROM books WHERE id = ?', [
      bookId,
    ]);
    final serial = indexed.isEmpty ? '' : indexed.first['status'] as String;
    final status = serial.isEmpty ? info.status : serial;
    final badges = [
      if (status != info.status && info.status.isNotEmpty) info.status,
    ];
    final tw = await display.lookup([
      info.title,
      info.author,
      status,
      info.description,
      info.publisher,
      ...badges,
      ...info.tags,
      for (final v in info.volumes) v.name,
    ]);
    return _json({
      'id': bookId,
      'title': tw(info.title),
      'author': tw(info.author),
      'status': tw(status),
      'badges': [for (final b in badges) tw(b)],
      'tags': [for (final t in info.tags) tw(t)],
      'intro': tw(info.description ?? ''),
      'publisher': info.publisher == null ? null : tw(info.publisher!),
      'cover': '/api/covers/$bookId',
      'volumes': [
        for (final v in info.volumes)
          {
            'name': v.name,
            'label': tw(v.name),
            'chapterCount': v.chapterCount,
            'downloaded': {
              'original': states[v.name]!.original,
              'tw': states[v.name]!.tw,
            },
            'updated': states[v.name]!.updated,
            'hasIllustrations': v.hasIllustrations,
            'quality': quality[v.name],
          },
      ],
      'follow': follow.isEmpty
          ? null
          : {
              'autoDownload': follow.first['auto_download'] == 1,
              'traditional': follow.first['traditional'] == 1,
            },
    });
  }

  Future<Response> _cover(Request req, String id) async {
    final bookId = int.parse(id);
    final file = File(p.join(dataDir, 'cache', 'covers', '$bookId.img'));
    if (!file.existsSync()) {
      var url = _bookCoverUrl(bookId);
      if (url == null || url.isEmpty) {
        url = _novelCache[bookId]?.$2.coverUrl;
      }
      if (url == null || url.isEmpty) return Response.notFound(null);
      try {
        final res = await _http
            .get(
              Uri.parse(url),
              headers: {
                'Referer': 'https://www.bilinovel.com/',
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
              },
            )
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 200 || res.bodyBytes.isEmpty) {
          return Response.notFound(null);
        }
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(res.bodyBytes);
      } catch (_) {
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

  String? _bookCoverUrl(int id) {
    final rows = db.select('SELECT cover_url FROM books WHERE id = ?', [id]);
    return rows.isEmpty ? null : rows.first['cover_url'] as String;
  }

  // ---- jobs ----

  Future<Response> _createJob(Request req) async {
    final body = await _body(req);
    final bookId = body['bookId'] is int
        ? body['bookId'] as int
        : int.tryParse('${body['bookId']}');
    final volumes = (body['volumes'] as List?)?.whereType<String>().toList();
    if (bookId == null || volumes == null || volumes.isEmpty) {
      return _error(400, '請選擇至少一卷');
    }
    String title;
    try {
      title = (await novel(bookId)).title;
    } catch (_) {
      title = '書號 $bookId';
    }
    final id = runner.enqueue(
      NewJob(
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
      "SELECT * FROM jobs WHERE status IN ('running','queued') "
      "ORDER BY status = 'running' DESC, queue_pos, id",
    );
    final finished = db.select(
      "SELECT * FROM jobs WHERE status NOT IN ('running','queued') "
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
    });
  }

  Map<String, Object?> _jobJson(Row r, String Function(String) tw) {
    final files = db.select(
      'SELECT MIN(id) id, variant FROM downloads WHERE job_id = ? GROUP BY file_path',
      [r['id']],
    );
    return {
      'id': r['id'],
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
    final statuses = (body['statuses'] as List?)?.whereType<String>().toSet();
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

  Future<Response> _retryJob(Request _, String id) async {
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

  Future<Response> _library(Request _) async {
    final rows = db.select(
      'SELECT MIN(id) id, book_id, book_title, file_path, variant, merged, '
      'file_size, MAX(created_at) created_at, MAX(editions) editions, '
      'MAX(sources) sources, MAX(images) images, '
      'MAX(missing_images) missing_images, '
      "GROUP_CONCAT(volume_name, '\u0001') volumes "
      'FROM downloads GROUP BY file_path ORDER BY created_at DESC',
    );
    // Books removed from the site index have no author; they still list.
    final authors = {
      for (final r in db.select(
        'SELECT id, author FROM books WHERE id IN '
        '(SELECT DISTINCT book_id FROM downloads)',
      ))
        r['id'] as int: r['author'] as String,
    };
    final tw = await display.lookup([
      ...authors.values,
      for (final r in rows) ...[
        r['book_title'] as String?,
        ...(r['volumes'] as String).split('\u0001'),
      ],
    ]);
    final books = <int, Map<String, Object?>>{};
    for (final r in rows) {
      final book = books.putIfAbsent(
        r['book_id'] as int,
        () => {
          'bookId': r['book_id'],
          'bookTitle': _tw(tw, r['book_title']),
          'author': _tw(tw, authors[r['book_id']]),
          'cover': '/api/covers/${r['book_id']}',
          'files': [],
        },
      );
      (book['files'] as List).add({
        'id': r['id'],
        'volumes': [
          for (final v in (r['volumes'] as String).split('\u0001')) tw(v),
        ],
        'variant': r['variant'],
        'merged': r['merged'] == 1,
        'size': r['file_size'],
        'createdAt': r['created_at'],
        'quality': _qualityJson(r),
        'url': '/files/${r['id']}',
      });
    }
    return _json({'books': books.values.toList()});
  }

  /// Quality of the newest analysed single-volume file of each volume; a
  /// merged file's numbers cover the whole book, so they are left out.
  Map<String, Map<String, Object?>> _volumeQuality(int bookId) {
    final result = <String, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT volume_name, editions, sources, images, missing_images '
      'FROM downloads WHERE book_id = ? AND merged = 0 '
      'AND images IS NOT NULL '
      'ORDER BY created_at DESC, id DESC',
      [bookId],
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
      'sources': decodeSources(r['sources'] as String?),
      'images': r['images'],
      'missingImages': r['missing_images'] ?? 0,
    };
  }

  String? _downloadPath(int id) {
    final rows = db.select('SELECT file_path FROM downloads WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : rows.first['file_path'] as String;
  }

  Response _deleteDownload(Request _, String id) {
    final rel = _downloadPath(int.parse(id));
    if (rel == null) return _error(404, '找不到這個檔案');
    _removeDownload(rel);
    return _json({'ok': true});
  }

  Future<Response> _deleteDownloads(Request req) async {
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

  void _removeDownload(String rel) {
    final file = File(p.join(runner.libraryDir, rel));
    if (file.existsSync()) file.deleteSync();
    final dir = file.parent;
    if (dir.existsSync() && dir.listSync().isEmpty) dir.deleteSync();
    db.execute('DELETE FROM downloads WHERE file_path = ?', [rel]);
  }

  /// Bundles the selected EPUBs (stored, since EPUBs are already compressed)
  /// into a temporary ZIP that is deleted once it has been streamed.
  Future<Response> _zipDownloads(Request req) async {
    final ids = _ids((req.url.queryParameters['ids'] ?? '').split(','));
    final paths = {for (final id in ids) ?_downloadPath(id)}
        .where((rel) => File(p.join(runner.libraryDir, rel)).existsSync())
        .toList();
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
        await encoder.addFile(File(p.join(runner.libraryDir, rel)), names[rel]);
      }
    } finally {
      await encoder.close();
    }
    final zip = File(zipPath);
    final books = paths.map((rel) => p.split(rel).first).toSet();
    final name = books.length == 1 ? '${books.single}.zip' : '輕小說.zip';
    final controller = StreamController<List<int>>();
    zip.openRead().listen(
      controller.add,
      onError: controller.addError,
      onDone: () {
        controller.close();
        if (zip.existsSync()) zip.deleteSync();
      },
    );
    return Response.ok(
      controller.stream,
      headers: {
        'Content-Type': 'application/zip',
        'Content-Length': '${zip.lengthSync()}',
        'Content-Disposition':
            "attachment; filename=\"books.zip\"; filename*=UTF-8''${Uri.encodeComponent(name)}",
      },
    );
  }

  Response _file(Request _, String id) {
    final rel = _downloadPath(int.parse(id));
    final file = rel == null ? null : File(p.join(runner.libraryDir, rel));
    if (file == null || !file.existsSync()) return _error(404, '找不到這個檔案');
    final name = p.basename(rel!);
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

  // ---- follows ----

  Future<Response> _listFollows(Request _) async {
    final rows = db.select(
      'SELECT * FROM follows ORDER BY has_update DESC, book_title',
    );
    final tw = await display.lookup([
      for (final r in rows) ...[
        r['book_title'] as String?,
        r['update_summary'] as String?,
      ],
    ]);
    return _json({
      'checking': follows.isRunning,
      'follows': [
        for (final r in rows)
          {
            'bookId': r['book_id'],
            'bookTitle': _tw(tw, r['book_title']),
            'autoDownload': r['auto_download'] == 1,
            'traditional': r['traditional'] == 1,
            'hasUpdate': r['has_update'] == 1,
            'updateSummary': _tw(tw, r['update_summary']),
            'lastCheckedAt': r['last_checked_at'],
          },
      ],
    });
  }

  Response _checkFollows(Request _) {
    unawaited(follows.checkAll());
    return _json({'ok': true});
  }

  Future<Response> _putFollow(Request req, String id) async {
    final bookId = int.parse(id);
    final body = await _body(req);
    String title;
    try {
      title = (await novel(bookId)).title;
    } catch (_) {
      title = '書號 $bookId';
    }
    db.execute(
      'INSERT INTO follows (book_id, book_title, auto_download, traditional) '
      'VALUES (?, ?, ?, ?) ON CONFLICT(book_id) DO UPDATE SET '
      'auto_download = excluded.auto_download, traditional = excluded.traditional, '
      'book_title = excluded.book_title',
      [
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

  Response _deleteFollow(Request _, String id) {
    db.execute('DELETE FROM follows WHERE book_id = ?', [int.parse(id)]);
    return _json({'ok': true});
  }

  Response _ackFollow(Request _, String id) {
    db.execute(
      "UPDATE follows SET has_update = 0, update_summary = '' WHERE book_id = ?",
      [int.parse(id)],
    );
    return _json({'ok': true});
  }
}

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

Future<Map<String, Object?>> _body(Request req) async {
  final text = await req.readAsString();
  if (text.isEmpty) return {};
  final decoded = jsonDecode(text);
  return decoded is Map<String, Object?> ? decoded : {};
}

String _short(Object e) {
  final s = '$e';
  return s.length > 200 ? '${s.substring(0, 200)}…' : s;
}

String _imageType(List<int> b) {
  if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50) return 'image/png';
  if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49) return 'image/gif';
  if (b.length > 11 && b[8] == 0x57 && b[9] == 0x45) return 'image/webp';
  return 'image/jpeg';
}
