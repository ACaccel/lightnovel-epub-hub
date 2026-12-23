/// Data exchanged with download engines (see docs/engines.md). Ids are
/// strings on the wire and ints here, since every source uses numeric ids.
class NovelInfo {
  final int id;
  final String title;
  final String author;
  final String status;
  final List<String> tags;
  final String? publisher;
  final String? description;
  final String? coverUrl;

  /// The source withdrew the text (e.g. for copyright reasons).
  final bool blocked;
  final List<VolumeInfo> volumes;

  const NovelInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.status,
    required this.tags,
    required this.publisher,
    required this.description,
    required this.coverUrl,
    required this.volumes,
    this.blocked = false,
  });

  factory NovelInfo.fromJson(Map<String, Object?> json) => NovelInfo(
    id: int.parse('${json['id']}'),
    title: json['title'] as String? ?? '',
    author: json['author'] as String? ?? '',
    status: json['status'] as String? ?? '',
    tags: [
      for (final t in json['tags'] as List? ?? const [])
        if (t is String && t.isNotEmpty) t,
    ],
    publisher: _nonEmpty(json['publisher']),
    description: _nonEmpty(json['description']),
    coverUrl: _nonEmpty(json['coverUrl']),
    blocked: json['blocked'] == true,
    volumes: [
      for (final v in json['volumes'] as List? ?? const [])
        VolumeInfo.fromJson(v as Map<String, Object?>),
    ],
  );

  Map<String, Object?> toJson() => {
    'id': '$id',
    'title': title,
    'author': author,
    'status': status,
    'tags': tags,
    'publisher': publisher,
    'description': description,
    'coverUrl': coverUrl,
    'blocked': blocked,
    'volumes': [for (final v in volumes) v.toJson()],
  };
}

class VolumeInfo {
  final String name;
  final int chapterCount;

  /// Fingerprint of the chapter list; changes when chapters are added,
  /// renamed or relinked, which is how "updated" volumes are detected.
  final String key;

  /// Whether the catalog lists an illustration chapter for the volume.
  final bool hasIllustrations;

  const VolumeInfo(
    this.name,
    this.chapterCount,
    this.key, {
    this.hasIllustrations = false,
  });

  factory VolumeInfo.fromJson(Map<String, Object?> json) => VolumeInfo(
    json['name'] as String,
    (json['chapterCount'] as num?)?.toInt() ?? 0,
    json['key'] as String? ?? '',
    hasIllustrations: json['hasIllustrations'] == true,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'chapterCount': chapterCount,
    'key': key,
    'hasIllustrations': hasIllustrations,
  };
}

/// One book page as reported by an engine's `probe` command; null fields
/// were absent on the page.
class ProbeEntry {
  final int id;
  final bool missing;
  final String? error;
  final String title;
  final String author;
  final String status;
  final List<String> tags;
  final String publisher;
  final String description;
  final String updated;
  final String words;
  final bool blocked;
  final String coverUrl;

  const ProbeEntry({
    required this.id,
    this.missing = false,
    this.error,
    this.title = '',
    this.author = '',
    this.status = '',
    this.tags = const [],
    this.publisher = '',
    this.description = '',
    this.updated = '',
    this.words = '',
    this.blocked = false,
    this.coverUrl = '',
  });

  factory ProbeEntry.fromJson(Map<String, Object?> json) => ProbeEntry(
    id: int.parse('${json['id']}'),
    missing: json['missing'] == true,
    error: json['error'] as String?,
    title: json['title'] as String? ?? '',
    author: json['author'] as String? ?? '',
    status: json['status'] as String? ?? '',
    tags: [
      for (final t in json['tags'] as List? ?? const [])
        if (t is String && t.isNotEmpty) t,
    ],
    publisher: json['publisher'] as String? ?? '',
    description: json['description'] as String? ?? '',
    updated: json['updated'] as String? ?? '',
    words: '${json['words'] ?? ''}',
    blocked: json['blocked'] == true,
    coverUrl: json['coverUrl'] as String? ?? '',
  );
}

/// Pre-download sample of one volume, as reported by an engine's `inspect`
/// command.
class VolumeInspection {
  final String volume;

  /// Set when this volume could not be inspected; the other fields are then
  /// defaults.
  final String? error;

  /// Lines of the sampled pages that credit a repost source ("转自 …"); the
  /// server reads editions and groups from them.
  final List<String> creditLines;

  /// Images in the illustration chapter's first page, or null when the
  /// volume has no illustration chapter.
  final int? illustrations;

  /// The illustration chapter continues on pages that were not read, so
  /// [illustrations] is a lower bound.
  final bool illustrationsPartial;
  final int imagesChecked;
  final int imagesDead;

  /// Characters of text on the first page of a text chapter, or null when
  /// no text page was read.
  final int? sampleChars;
  final bool blocked;

  const VolumeInspection({
    required this.volume,
    this.error,
    this.creditLines = const [],
    this.illustrations,
    this.illustrationsPartial = false,
    this.imagesChecked = 0,
    this.imagesDead = 0,
    this.sampleChars,
    this.blocked = false,
  });

  factory VolumeInspection.fromJson(Map<String, Object?> json) =>
      VolumeInspection(
        volume: json['volume'] as String,
        error: json['error'] as String?,
        creditLines: [
          for (final l in json['creditLines'] as List? ?? const [])
            if (l is String && l.isNotEmpty) l,
        ],
        illustrations: (json['illustrations'] as num?)?.toInt(),
        illustrationsPartial: json['illustrationsPartial'] == true,
        imagesChecked: (json['imagesChecked'] as num?)?.toInt() ?? 0,
        imagesDead: (json['imagesDead'] as num?)?.toInt() ?? 0,
        sampleChars: (json['sampleChars'] as num?)?.toInt(),
        blocked: json['blocked'] == true,
      );

  Map<String, Object?> toJson() => error != null
      ? {'volume': volume, 'error': error}
      : {
          'volume': volume,
          'creditLines': creditLines,
          'illustrations': illustrations,
          'illustrationsPartial': illustrationsPartial,
          'imagesChecked': imagesChecked,
          'imagesDead': imagesDead,
          'sampleChars': sampleChars,
          'blocked': blocked,
        };
}

/// Marks stdout lines of an engine's `download` command that carry events.
const engineEventPrefix = '@@ENGINE ';

/// The `code` of an engine failure that says the site limited the request
/// rate (docs/engines.md); the only code the protocol defines.
const rateLimitedCode = 'rate_limited';

/// A failure of an engine, or of a site read the way an engine reads it:
/// the message for people and the protocol's machine-readable [code].
class EngineException implements Exception {
  final String message;

  /// What kind of failure this is, when the engine said so; null otherwise.
  final String? code;

  const EngineException(this.message, {this.code});

  /// The failure an engine reports as [json]: its last stdout line
  /// `{"error": "<message>", "code": …}`, or its `error` event, which
  /// carries the message as `message`. Null when [json] is neither.
  static EngineException? fromJson(Map<String, Object?> json) {
    final message = json['type'] == 'error' ? json['message'] : json['error'];
    if (message is! String) return null;
    final code = json['code'];
    return EngineException(message, code: code is String ? code : null);
  }

  @override
  String toString() => message;
}

/// Whether [error] says a site limited the request rate. The site answered,
/// so this is no sign that it is down, and asking again at once only
/// prolongs the limit. Decided here alone, from the typed code and never
/// from the message text.
bool isRateLimit(Object? error) =>
    error is EngineException && error.code == rateLimitedCode;

String? _nonEmpty(Object? v) => v is String && v.isNotEmpty ? v : null;

/// An error's message for people, without Dart's type prefix ("Bad state:",
/// "FormatException:"), which means nothing to them.
String errorText(Object e) => switch (e) {
  StateError(:final message) => message,
  FormatException(:final message) => message,
  ArgumentError(:final message?) => '$message',
  _ => '$e'.replaceFirst(RegExp(r'^Exception: '), ''),
};
