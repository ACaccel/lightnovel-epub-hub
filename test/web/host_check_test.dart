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
      expect(isAllowedHost(host, const {}), isTrue, reason: host);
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
      'localhost evil.example',
    ]) {
      expect(isAllowedHost(host, const {}), isFalse, reason: '$host');
    }
  });

  test('allowed names are read without ports, ignoring case', () {
    expect(parseAllowedHosts(''), isEmpty);
    expect(
      parseAllowedHosts(' Box.Tailnet.ts.net, 192.168.1.5 ,,nas,[FD7A::1],::1'),
      {'box.tailnet.ts.net', '192.168.1.5', 'nas', '[fd7a::1]', '[::1]'},
    );
    for (final bad in [
      'box.ts.net:8445',
      'http://box.ts.net',
      'box.ts.net/',
      '*.ts.net',
      'a b',
      '[box]',
      '-box',
    ]) {
      expect(
        () => parseAllowedHosts('nas,$bad'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains(bad),
          ),
        ),
        reason: bad,
      );
    }
  });

  test('an allowed name passes with any port and any case', () {
    final allowed = parseAllowedHosts('box.tailnet.ts.net,[fd7a::1]');
    for (final host in [
      'box.tailnet.ts.net',
      'Box.Tailnet.TS.net:8445',
      '[FD7A::1]:8445',
      '127.0.0.1:8445',
    ]) {
      expect(isAllowedHost(host, allowed), isTrue, reason: host);
    }
    for (final host in [
      null,
      'evil.example',
      'box.tailnet.ts.net.evil.example',
      'xbox.tailnet.ts.net',
      'tailnet.ts.net',
    ]) {
      expect(isAllowedHost(host, allowed), isFalse, reason: '$host');
    }
  });

  group('the Host check', () {
    late int reached;

    Handler checked([Set<String> allowed = const {}]) => const Pipeline()
        .addMiddleware(allowedHostsOnly(allowed))
        .addHandler((_) {
          reached++;
          return Response.ok('ok');
        });

    Future<Response> get(Handler handler, String path, String? host) async =>
        handler(
          Request(
            'GET',
            Uri.parse('http://127.0.0.1:8445$path'),
            headers: {'host': ?host},
          ),
        );

    setUp(() => reached = 0);

    test('refuses a rebound name before the handler runs', () async {
      final handler = checked();
      for (final path in ['/', '/api/status', '/files/1', '/opds']) {
        final refused = await get(handler, path, 'rebound.evil.example:8445');
        expect(refused.statusCode, 403, reason: path);
        expect(refused.headers['content-type'], contains('application/json'));
        // The message has to help in the Windows build and in a container.
        final body = await refused.readAsString();
        expect(body, contains('127.0.0.1'));
        expect(body, contains('ALLOWED_HOSTS'));
      }
      expect((await get(handler, '/', null)).statusCode, 403);
      expect(reached, 0);

      expect(
        (await get(handler, '/api/status', '127.0.0.1:8445')).statusCode,
        200,
      );
      expect((await get(handler, '/', 'localhost:8445')).statusCode, 200);
      expect(reached, 2);
    });

    test('lets the deployment\'s own names through', () async {
      final handler = checked(parseAllowedHosts('box.tailnet.ts.net'));
      expect(
        (await get(handler, '/api/status', 'box.tailnet.ts.net')).statusCode,
        200,
      );
      expect(
        (await get(handler, '/api/status', '127.0.0.1:8445')).statusCode,
        200,
      );
      expect(
        (await get(handler, '/api/status', 'rebound.evil.example')).statusCode,
        403,
      );
      expect(reached, 2);
    });
  });
}
