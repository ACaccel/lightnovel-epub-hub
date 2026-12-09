import 'dart:io';

import 'package:lightnovel_epub_hub/web/static_files.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Handler handler;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('web_test');
    File('${dir.path}/index.html').writeAsStringSync('<p>hi</p>');
    File('${dir.path}/app.js').writeAsStringSync('1;');
    handler = webUiHandler(dir.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<Response> get(String path) => Future.sync(
    () => handler(Request('GET', Uri.parse('http://localhost$path'))),
  );

  test('asks browsers to revalidate UI files', () async {
    for (final path in ['/', '/app.js']) {
      final res = await get(path);
      expect(res.statusCode, 200, reason: path);
      expect(res.headers['cache-control'], 'no-cache', reason: path);
    }
  });

  test('sends the page security headers', () async {
    for (final path in ['/', '/app.js', '/missing.js']) {
      final res = await get(path);
      expect(res.headers['x-content-type-options'], 'nosniff', reason: path);
      expect(res.headers['referrer-policy'], 'same-origin', reason: path);
      expect(
        res.headers['content-security-policy'],
        contentSecurityPolicy,
        reason: path,
      );
    }
    // Nothing inline runs, data: images are the favicon and mock covers,
    // and no other site may frame the page.
    final directives = {
      for (final d in contentSecurityPolicy.split(';'))
        d.trim().split(' ').first: d.trim().split(' ').skip(1).toList(),
    };
    expect(directives['script-src'], ["'self'"]);
    expect(directives['frame-ancestors'], ["'none'"]);
    expect(directives['style-src'], ["'self'"]);
    expect(directives['img-src'], ["'self'", 'data:']);
    expect(directives['connect-src'], ["'self'"]);
  });
}
