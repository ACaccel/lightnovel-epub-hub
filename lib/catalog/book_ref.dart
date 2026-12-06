const _hosts = ['bilinovel.com', 'bilinovel.net', 'linovelib.com'];

final _paths = [
  RegExp(r'^/novel/(\d+)\.html$'),
  RegExp(r'^/novel/(\d+)/catalog/?$'),
  RegExp(r'^/novel/(\d+)/[^/]+\.html$'),
  RegExp(r'^/download/(\d+)\.html$'),
];

/// Extracts a book id from a bare number or a known site URL; null otherwise.
int? parseBookRef(String input) {
  final text = input.trim();
  if (RegExp(r'^\d+$').hasMatch(text)) {
    final id = int.tryParse(text);
    return (id != null && id > 0) ? id : null;
  }
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null || !uri.hasAuthority) return null;
  final host = uri.host.toLowerCase();
  if (!_hosts.any((h) => host == h || host.endsWith('.$h'))) return null;
  for (final p in _paths) {
    final m = p.firstMatch(uri.path);
    if (m != null) {
      final id = int.tryParse(m.group(1)!);
      if (id != null && id > 0) return id;
    }
  }
  return null;
}
