/// One file of the library, as the library listing reports it.
class LibraryFile {
  /// The download record the file is served by (`/files/<id>`).
  final int id;
  final String source;
  final String sourceLabel;

  /// Names of the volumes in the file.
  final List<String> volumes;

  /// The script the file is in, as a variant code (`Script.variant`).
  final String variant;
  final bool merged;
  final int size;

  /// When the file was stored, ISO 8601.
  final String createdAt;

  /// The quality signals as the API reports them; null when the file has
  /// not been analysed yet.
  final Map<String, Object?>? quality;

  /// File name without the extension.
  final String name;

  /// Library path as stored in the database (`/`-separated).
  final String path;

  const LibraryFile({
    required this.id,
    required this.source,
    required this.sourceLabel,
    required this.volumes,
    required this.variant,
    required this.merged,
    required this.size,
    required this.createdAt,
    required this.quality,
    required this.name,
    required this.path,
  });

  String get url => '/files/$id';

  Map<String, Object?> toJson() => {
    'id': id,
    'source': source,
    'sourceLabel': sourceLabel,
    'volumes': volumes,
    'variant': variant,
    'merged': merged,
    'size': size,
    'createdAt': createdAt,
    'quality': quality,
    'name': name,
    'path': path,
    'url': url,
  };
}

/// One book folder of a script root with its files. Volumes of one work
/// downloaded from different sources share a folder, so [source] and
/// [bookId] are those of its newest file and [refs] lists every book in it.
class LibraryBook {
  /// The folder's library path, which identifies the entry.
  final String key;

  /// The script root the folder is under, as a variant code.
  final String script;
  final String source;
  final int bookId;
  final String bookTitle;

  /// Every `source:bookId` with a file in the folder.
  final List<String> refs;

  /// Null when the book is gone from its source's catalog.
  final String? author;
  final List<LibraryFile> files;

  const LibraryBook({
    required this.key,
    required this.script,
    required this.source,
    required this.bookId,
    required this.bookTitle,
    required this.refs,
    required this.author,
    required this.files,
  });

  /// The work's cover from its site.
  String get cover => '/api/covers/$source/$bookId';

  Map<String, Object?> toJson() => {
    'key': key,
    'script': script,
    'source': source,
    'bookId': bookId,
    'bookTitle': bookTitle,
    'refs': refs,
    'author': author,
    'cover': cover,
    'files': [for (final f in files) f.toJson()],
  };
}
