import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

/// Wrong passwords one address may send per [_window] before it has to wait.
const _maxFailures = 10;
const _window = Duration(minutes: 1);

/// Addresses remembered at once; beyond it the expired ones are dropped.
const _maxTracked = 1024;

/// Shortest password [readerPort] is meant to run with; checked at startup.
const minReaderPasswordLength = 8;

/// The handler of the read-only port: the reader catalog and the library
/// files, and nothing that changes state.
///
/// The main port has no login and is kept on the loopback address or behind
/// a private network. This one is what a deployment without such a network
/// publishes to the local network, so that reader apps on other devices
/// reach the catalog while the UI and the API stay on the server itself.
///
/// [catalog] must link only to itself and to [files]. A redirect from either
/// (a file without an embedded cover points at the site's cover under
/// `/api/`) is answered as not found, since its target is not served here.
///
/// With [password], every request needs HTTP Basic credentials carrying it;
/// the user name is ignored, as there is only one user. Credentials also
/// keep a website that rebinds its name to this address from reading the
/// catalog through a browser, which holds none for that name.
Handler readerPort({
  required Handler catalog,
  required Handler files,
  String? password,
  DateTime Function()? now,
}) {
  final served = Cascade().add(catalog).add(files).handler;
  final expected = password == null ? null : _digest(password);
  final failures = <String, (DateTime, int)>{};
  final clock = now ?? DateTime.now;

  return (request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return Response(405, headers: {'Allow': 'GET, HEAD'});
    }
    if (expected != null) {
      final sent = _basicPassword(request.headers['authorization']);
      // Readers ask once without credentials to learn that they are needed;
      // only an actual guess counts against the address.
      if (sent == null) return _unauthorized();
      final address = _address(request);
      final time = clock();
      final (since, count) = failures[address] ?? (time, 0);
      final current = time.difference(since) < _window;
      if (current && count >= _maxFailures) {
        // Refused before comparing, so waiting is the only way to learn
        // whether a further guess was right.
        final wait = _window - time.difference(since);
        return Response(429, headers: {'Retry-After': '${wait.inSeconds + 1}'});
      }
      if (!_same(_digest(sent), expected)) {
        if (failures.length >= _maxTracked) {
          failures.removeWhere((_, v) => time.difference(v.$1) >= _window);
          // Still full of live entries: forget them rather than grow.
          if (failures.length >= _maxTracked) failures.clear();
        }
        failures[address] = current ? (since, count + 1) : (time, 1);
        return _unauthorized();
      }
    }
    final response = await served(request);
    final status = response.statusCode;
    return status >= 300 && status < 400 ? Response.notFound('') : response;
  };
}

Response _unauthorized() => Response.unauthorized(
  '',
  headers: {'WWW-Authenticate': 'Basic realm="OPDS", charset="UTF-8"'},
);

/// The password in a Basic `Authorization` header; null when the header is
/// missing or is not valid Basic credentials.
String? _basicPassword(String? header) {
  if (header == null) return null;
  final parts = header.trim().split(RegExp(r'\s+'));
  if (parts.length != 2 || parts[0].toLowerCase() != 'basic') return null;
  try {
    final pair = utf8.decode(base64.decode(parts[1]));
    final colon = pair.indexOf(':');
    return colon < 0 ? null : pair.substring(colon + 1);
  } on FormatException {
    return null;
  }
}

List<int> _digest(String s) => sha256.convert(utf8.encode(s)).bytes;

/// Compares two digests without stopping at the first difference, so the
/// time taken says nothing about how much of a guess was right.
bool _same(List<int> a, List<int> b) {
  var diff = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String _address(Request request) {
  final info = request.context['shelf.io.connection_info'];
  return info is HttpConnectionInfo ? info.remoteAddress.address : '';
}
