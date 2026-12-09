import '../sources/sources.dart';

/// A book in one source.
typedef BookRef = ({String source, int id});

const _hosts = {
  bilinovel: ['bilinovel.com', 'bilinovel.net', 'linovelib.com'],
  wenku8: ['wenku8.net', 'wenku8.com', 'wenku8.cc'],
};

final _paths = {
  bilinovel: [
    RegExp(r'^/novel/(\d+)\.html$'),
    RegExp(r'^/novel/(\d+)/catalog/?$'),
    RegExp(r'^/novel/(\d+)/[^/]+\.html$'),
    RegExp(r'^/download/(\d+)\.html$'),
  ],
  wenku8: [
    RegExp(r'^/book/(\d+)\.htm$'),
    RegExp(r'^/novel/\d+/(\d+)/(?:index|\d+)\.htm$'),
    RegExp(r'^/modules/article/articleinfo\.php$'),
  ],
};

/// Extracts a book from a known site URL; null otherwise.
///
/// Bare numbers are not accepted because titles can be numeric too.
BookRef? parseBookRef(String input) {
  final text = input.trim();
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null || !uri.hasAuthority) return null;
  final host = uri.host.toLowerCase();
  for (final MapEntry(key: source, value: hosts) in _hosts.entries) {
    if (!hosts.any((h) => host == h || host.endsWith('.$h'))) continue;
    for (final p in _paths[source]!) {
      final m = p.firstMatch(uri.path);
      if (m == null) continue;
      final raw = m.groupCount > 0 ? m.group(1) : uri.queryParameters['id'];
      final id = int.tryParse(raw ?? '');
      if (id != null && id > 0) return (source: source, id: id);
    }
  }
  return null;
}
