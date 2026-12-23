import 'dart:convert';

import 'package:lightnovel_epub_hub/library/library_book.dart';
import 'package:lightnovel_epub_hub/web/opds.dart';
import 'package:lightnovel_epub_hub/web/reader_port.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

String _basic(String user, String password) =>
    'Basic ${base64.encode(utf8.encode('$user:$password'))}';

void main() {
  late DateTime time;
  late List<String> served;

  Handler port({String? password}) => readerPort(
    catalog: Opds(
      library: ({bool traditional = true}) async => const [
        LibraryBook(
          key: '繁體/無職轉生',
          script: 'tw',
          source: 'wenku8',
          bookId: 7,
          bookTitle: '無職轉生',
          refs: ['wenku8:7'],
          author: '',
          files: [
            LibraryFile(
              id: 3,
              source: 'wenku8',
              sourceLabel: '輕小說文庫',
              volumes: ['第1卷'],
              variant: 'tw',
              merged: false,
              size: 1024,
              createdAt: '2026-12-03T00:00:00Z',
              quality: null,
              name: '無職轉生 第1卷',
              path: '繁體/無職轉生/無職轉生 第1卷.epub',
            ),
          ],
        ),
      ],
      sourceLabels: const {'wenku8': '輕小說文庫'},
      normalize: (inputs) async => inputs,
      siteCovers: false,
    ).handler,
    files: (request) {
      served.add(request.url.path);
      return switch (request.url.path) {
        'files/3' => Response.ok('epub'),
        // A file without an embedded cover points at the site's cover.
        'files/3/cover' => Response.found('/api/covers/wenku8/7'),
        _ => Response.notFound(''),
      };
    },
    password: password,
    now: () => time,
  );

  Future<Response> send(
    Handler handler,
    String path, {
    String method = 'GET',
    String? authorization,
  }) async => handler(
    Request(
      method,
      Uri.parse('http://192.168.1.5:8446$path'),
      headers: {'Authorization': ?authorization},
    ),
  );

  setUp(() {
    time = DateTime.utc(2026, 12, 14);
    served = [];
  });

  test('serves the catalog and the files', () async {
    final handler = port();
    expect((await send(handler, '/opds/tw')).statusCode, 200);
    final file = await send(handler, '/files/3');
    expect(await file.readAsString(), 'epub');
  });

  test('answers to whatever name the network reaches it by', () async {
    // Unlike the main port it has no Host check: readers use the server's
    // address on the local network, which no setting lists.
    final handler = port();
    for (final host in ['192.168.1.5:8446', 'nas.lan:8446', 'reader.example']) {
      final res = await handler(
        Request(
          'GET',
          Uri.parse('http://192.168.1.5:8446/opds/tw'),
          headers: {'host': host},
        ),
      );
      expect(res.statusCode, 200, reason: host);
    }
  });

  test('the catalog links nothing outside the port', () async {
    final handler = port();
    for (final path in ['/opds', '/opds/tw', '/opds/tw/works']) {
      final body = await (await send(handler, path)).readAsString();
      expect(body, isNot(contains('/api/')), reason: path);
    }
    final works = await (await send(handler, '/opds/tw/works')).readAsString();
    expect(works, contains('/files/3/cover'));
  });

  test('a redirect out of the port is answered as not found', () async {
    expect((await send(port(), '/files/3/cover')).statusCode, 404);
  });

  test('has neither the UI nor the API', () async {
    final handler = port();
    for (final path in ['/', '/app.js', '/api/status', '/api/library']) {
      expect((await send(handler, path)).statusCode, 404, reason: path);
    }
  });

  test('refuses every method that could change something', () async {
    final handler = port();
    for (final method in ['POST', 'PUT', 'DELETE', 'PATCH']) {
      final res = await send(handler, '/files/3', method: method);
      expect(res.statusCode, 405, reason: method);
    }
    expect(served, isEmpty);
  });

  group('with a password', () {
    test('asks for credentials before serving anything', () async {
      final res = await send(port(password: 'correct horse'), '/opds/tw');
      expect(res.statusCode, 401);
      expect(res.headers['www-authenticate'], startsWith('Basic '));
      expect(served, isEmpty);
    });

    test('accepts the password under any user name', () async {
      final handler = port(password: 'correct:horse 馬');
      for (final user in ['', 'reader', '讀者']) {
        final res = await send(
          handler,
          '/files/3',
          authorization: _basic(user, 'correct:horse 馬'),
        );
        expect(res.statusCode, 200, reason: user);
      }
    });

    test('refuses a wrong password and malformed credentials', () async {
      final handler = port(password: 'correct horse');
      for (final header in [
        _basic('reader', 'wrong'),
        _basic('correct horse', ''),
        'Basic !!!',
        'Basic ${base64.encode(utf8.encode('no-colon'))}',
        'Bearer correct horse',
      ]) {
        final res = await send(handler, '/opds/tw', authorization: header);
        expect(res.statusCode, 401, reason: header);
      }
    });

    test('makes an address wait after repeated wrong guesses', () async {
      final handler = port(password: 'correct horse');
      final right = _basic('reader', 'correct horse');
      for (var i = 0; i < 10; i++) {
        final res = await send(
          handler,
          '/opds/tw',
          authorization: _basic('reader', 'guess $i'),
        );
        expect(res.statusCode, 401);
      }
      // Even the right password waits, so guessing on tells nothing.
      final blocked = await send(handler, '/opds/tw', authorization: right);
      expect(blocked.statusCode, 429);
      expect(int.parse(blocked.headers['retry-after']!), greaterThan(0));
      // Asking without credentials is not a guess and is still answered.
      expect((await send(handler, '/opds/tw')).statusCode, 401);

      time = time.add(const Duration(minutes: 1));
      final after = await send(handler, '/opds/tw', authorization: right);
      expect(after.statusCode, 200);
    });

    test('right answers do not use up the guesses', () async {
      final handler = port(password: 'correct horse');
      for (var i = 0; i < 30; i++) {
        final res = await send(
          handler,
          '/opds/tw',
          authorization: _basic('reader', 'correct horse'),
        );
        expect(res.statusCode, 200);
      }
    });
  });
}
