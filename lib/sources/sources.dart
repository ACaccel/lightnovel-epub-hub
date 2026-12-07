/// How the server presents and indexes a source. Downloading is the
/// engine's job (lib/engines); this is only what the server itself needs.
class SourceInfo {
  final String id;

  /// Display name in the UI (Traditional Chinese).
  final String label;

  /// Referer sent when fetching cover images.
  final String referer;

  /// The book's page on the site, shown as a link.
  final String Function(int bookId) bookUrl;

  const SourceInfo({
    required this.id,
    required this.label,
    required this.referer,
    required this.bookUrl,
  });
}

const bilinovel = 'bilinovel';
const wenku8 = 'wenku8';

final sources = <String, SourceInfo>{
  bilinovel: SourceInfo(
    id: bilinovel,
    label: '嗶哩輕小說',
    referer: 'https://www.bilinovel.com/',
    bookUrl: (id) => 'https://www.bilinovel.com/novel/$id.html',
  ),
  wenku8: SourceInfo(
    id: wenku8,
    label: '輕小說文庫',
    referer: 'https://www.wenku8.net/',
    bookUrl: (id) => 'https://www.wenku8.net/book/$id.htm',
  ),
};

bool isKnownSource(String id) => sources.containsKey(id);
