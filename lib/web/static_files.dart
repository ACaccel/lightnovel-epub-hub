import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

/// Serves the web UI. Without an explicit policy browsers cache files by
/// heuristic, so after a deploy a page could pair the new index.html with an
/// old app.js. `no-cache` makes them revalidate each time, which costs a 304.
Handler webUiHandler(String webDir) {
  final files = createStaticHandler(webDir, defaultDocument: 'index.html');
  return (request) async {
    final response = await files(request);
    if (response.headers.containsKey('cache-control')) return response;
    return response.change(headers: {'cache-control': 'no-cache'});
  };
}
