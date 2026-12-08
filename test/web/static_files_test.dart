import 'dart:io';

import 'package:lightnovel_epub_hub/web/static_files.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  test('asks browsers to revalidate UI files', () async {
    final dir = Directory.systemTemp.createTempSync('web_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/index.html').writeAsStringSync('<p>hi</p>');
    File('${dir.path}/app.js').writeAsStringSync('1;');
    final handler = webUiHandler(dir.path);

    for (final path in ['/', '/app.js']) {
      final res = await handler(
        Request('GET', Uri.parse('http://localhost$path')),
      );
      expect(res.statusCode, 200, reason: path);
      expect(res.headers['cache-control'], 'no-cache', reason: path);
    }
  });
}
