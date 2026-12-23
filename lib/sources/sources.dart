/// How the server presents and indexes a source. Downloading is the
/// engine's job (lib/engines); this is only what the server itself needs.
class SourceInfo {
  final String id;

  /// Display name in the UI (Traditional Chinese).
  final String label;

  /// Referer sent when fetching cover images.
  final String referer;

  /// The site's domains. Its book pages and cover images are on them or on
  /// their subdomains, under any of the names the site goes by.
  final List<String> domains;

  /// The book's page on the site, shown as a link.
  final String Function(int bookId) bookUrl;

  const SourceInfo({
    required this.id,
    required this.label,
    required this.referer,
    required this.domains,
    required this.bookUrl,
  });

  /// Whether [host] is one of the site's [domains] or a subdomain of one.
  bool serves(String host) {
    final name = host.toLowerCase();
    return domains.any((d) => name == d || name.endsWith('.$d'));
  }
}

const bilinovel = 'bilinovel';
const wenku8 = 'wenku8';

/// Browser identity the server sends with its own requests to the sites
/// (listing pages, covers).
const mobileUserAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

final sources = Map<String, SourceInfo>.unmodifiable({
  bilinovel: SourceInfo(
    id: bilinovel,
    label: '嗶哩輕小說',
    referer: 'https://www.bilinovel.com/',
    domains: ['bilinovel.com', 'bilinovel.net', 'linovelib.com'],
    bookUrl: (id) => 'https://www.bilinovel.com/novel/$id.html',
  ),
  wenku8: SourceInfo(
    id: wenku8,
    label: '輕小說文庫',
    referer: 'https://www.wenku8.net/',
    domains: ['wenku8.net', 'wenku8.com', 'wenku8.cc'],
    bookUrl: (id) => 'https://www.wenku8.net/book/$id.htm',
  ),
});
