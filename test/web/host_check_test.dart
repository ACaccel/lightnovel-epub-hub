import 'package:lightnovel_epub_hub/web/host_check.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  test('only loopback names pass, with or without a port', () {
    for (final host in [
      '127.0.0.1',
      '127.0.0.1:8445',
      'localhost',
      'LOCALHOST:8445',
      '[::1]',
      '[::1]:8445',
    ]) {
      expect(isLoopbackHost(host), isTrue, reason: host);
    }
    for (final host in [
      null,
      '',
      'evil.example',
      'evil.example:8445',
      '127.0.0.1.evil.example',
      'localhost.evil.example',
      '127.0.0.2',
      '0.0.0.0:8445',
      '192.168.1.5:8445',
      '::1',
      '127.0.0.1:8445:1',
    ]) {
      expect(isLoopbackHost(host), isFalse, reason: host);
    }
  });

  test('a foreign Host is refused before the handler runs', () async {
    var reached = 0;
    final handler = const Pipeline()
        .addMiddleware(loopbackHostOnly())
        .addHandler((_) {
          reached++;
          return Response.ok('ok');
        });
    Future<Response> get(String path, String? host) async => handler(
      Request(
        'GET',
        Uri.parse('http://127.0.0.1:8445$path'),
        headers: {'host': ?host},
      ),
    );

    for (final path in ['/', '/api/status', '/files/1', '/opds']) {
      final refused = await get(path, 'rebound.evil.example:8445');
      expect(refused.statusCode, 403, reason: path);
      expect(refused.headers['content-type'], contains('application/json'));
    }
    expect((await get('/', null)).statusCode, 403);
    expect(reached, 0);

    expect((await get('/api/status', '127.0.0.1:8445')).statusCode, 200);
    expect((await get('/', 'localhost:8445')).statusCode, 200);
    expect(reached, 2);
  });
}
