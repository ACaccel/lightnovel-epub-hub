import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

/// What the UI page may load: its own scripts, styles and API, and images
/// also from `data:` (the favicon and the `?mock` covers). No inline script
/// or style attribute runs, so app.js sets styles through the CSSOM. No
/// other site can frame the page, so it cannot trick the user into clicking
/// its buttons.
const contentSecurityPolicy =
    "default-src 'self'; script-src 'self'; "
    "style-src 'self'; img-src 'self' data:; "
    "connect-src 'self'; object-src 'none'; base-uri 'none'; "
    "form-action 'self'; frame-ancestors 'none'";

/// Serves the web UI. Without an explicit policy browsers cache files by
/// heuristic, so after a deploy a page could pair the new index.html with an
/// old app.js. `no-cache` makes them revalidate each time, which costs a 304.
///
/// Only these responses carry the page's security headers; `/files` and
/// `/opds` serve reader apps and are left as they are.
Handler webUiHandler(String webDir) {
  final files = createStaticHandler(webDir, defaultDocument: 'index.html');
  return (request) async {
    final response = await files(request);
    return response.change(
      headers: {
        if (!response.headers.containsKey('cache-control'))
          'cache-control': 'no-cache',
        'x-content-type-options': 'nosniff',
        'content-security-policy': contentSecurityPolicy,
        'referrer-policy': 'same-origin',
      },
    );
  };
}
