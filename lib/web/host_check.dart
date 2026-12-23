import 'dart:io';

import 'package:shelf/shelf.dart';

/// A `Host` header: a name, an IPv4 address or a bracketed IPv6 address,
/// then an optional port.
final _hostHeader = RegExp(r'^(\[[0-9a-f:.]+\]|[^:\[\]\s]+)(:\d{1,5})?$');

const _loopbackNames = {'127.0.0.1', 'localhost', '[::1]'};

final _hostName = RegExp(
  r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$',
);

/// The host of [header], a request's `Host` header, in lower case and
/// without the port; null when the header is missing or malformed.
String? _hostOf(String? header) {
  if (header == null) return null;
  return _hostHeader.firstMatch(header.toLowerCase())?.group(1);
}

/// Whether [host], a request's `Host` header, names this computer's
/// loopback address.
bool isLoopbackHost(String? host) => _loopbackNames.contains(_hostOf(host));

/// Whether [host], a request's `Host` header, is a loopback name or one of
/// [allowed] (lower case, as [parseAllowedHosts] returns them).
bool isAllowedHost(String? host, Set<String> allowed) {
  final name = _hostOf(host);
  return _loopbackNames.contains(name) || allowed.contains(name);
}

/// The names of an `ALLOWED_HOSTS` value: host names or addresses separated
/// by commas, without a port. They are compared with the `Host` header
/// ignoring case; an IPv6 address is returned in the header's bracketed
/// form. Throws a [FormatException] naming the entries that are neither.
Set<String> parseAllowedHosts(String value) {
  final names = <String>{};
  final invalid = <String>[];
  for (final raw in value.split(',')) {
    final entry = raw.trim().toLowerCase();
    if (entry.isEmpty) continue;
    final bare = entry.startsWith('[') && entry.endsWith(']')
        ? entry.substring(1, entry.length - 1)
        : entry;
    final address = InternetAddress.tryParse(bare);
    if (address != null && address.type == InternetAddressType.IPv6) {
      names.add('[$bare]');
    } else if (bare == entry && _hostName.hasMatch(entry)) {
      names.add(entry);
    } else {
      invalid.add(raw.trim());
    }
  }
  if (invalid.isNotEmpty) {
    throw FormatException(
      'not a host name or address without a port: ${invalid.join(', ')}',
    );
  }
  return names;
}

/// Refuses every request whose `Host` is neither a loopback name nor one of
/// [allowed], before any routing.
///
/// The server has no login and listens on plain HTTP. A website can point
/// its own name at the server's address (DNS rebinding); the browser then
/// treats the server as that site, sends `Sec-Fetch-Site: same-origin`, and
/// lets the page read the answers and call the API. The `Host` header still
/// carries the site's name, so it tells those requests apart from the app
/// window and the user's own tabs, which use 127.0.0.1 or a name the
/// deployment lists (`ALLOWED_HOSTS`, such as its tailnet name).
Middleware allowedHostsOnly([Set<String> allowed = const {}]) =>
    (inner) => (request) {
      if (isAllowedHost(request.headers['host'], allowed)) {
        return inner(request);
      }
      return Response.forbidden(
        '{"error":"不接受這個主機名稱：請用 http://127.0.0.1 開啟，'
        '或把這個名稱加進 ALLOWED_HOSTS 設定"}',
        headers: {'Content-Type': 'application/json; charset=utf-8'},
      );
    };
