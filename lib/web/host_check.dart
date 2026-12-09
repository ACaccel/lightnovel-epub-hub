import 'package:shelf/shelf.dart';

final _loopbackHost = RegExp(
  r'^(127\.0\.0\.1|localhost|\[::1\])(:\d{1,5})?$',
  caseSensitive: false,
);

/// Whether [host], a request's `Host` header, names this computer's
/// loopback address.
bool isLoopbackHost(String? host) =>
    host != null && _loopbackHost.hasMatch(host);

/// Refuses every request whose `Host` is not a loopback name, before any
/// routing (Windows build only).
///
/// The server there listens on plain HTTP at 127.0.0.1. A website can point
/// its own name at 127.0.0.1 (DNS rebinding); the browser then treats the
/// server as that site, sends `Sec-Fetch-Site: same-origin`, and lets the
/// page read the answers. The `Host` header still carries the site's name,
/// so it tells those requests apart from the app window and the user's own
/// tabs, which use 127.0.0.1.
Middleware loopbackHostOnly() =>
    (inner) => (request) {
      if (isLoopbackHost(request.headers['host'])) return inner(request);
      return Response.forbidden(
        '{"error":"只接受從 http://127.0.0.1 開啟的頁面"}',
        headers: {'Content-Type': 'application/json; charset=utf-8'},
      );
    };
