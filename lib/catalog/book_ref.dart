import '../sources/sources.dart';

/// A book in one source.
typedef BookRef = ({String source, int id});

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
  for (final MapEntry(key: source, value: site) in sources.entries) {
    if (!site.serves(uri.host)) continue;
    for (final p in _paths[source] ?? const <RegExp>[]) {
      final m = p.firstMatch(uri.path);
      if (m == null) continue;
      final raw = m.groupCount > 0 ? m.group(1) : uri.queryParameters['id'];
      final id = int.tryParse(raw ?? '');
      if (id != null && id > 0) return (source: source, id: id);
    }
  }
  return null;
}
