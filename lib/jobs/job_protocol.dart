/// Marks stdout lines of the job process that carry JSON events.
const eventPrefix = '@@BNS-EVENT ';

/// Input of one job process, written to a JSON file by the server.
class JobSpec {
  final String source;
  final int bookId;

  /// Title used for the library folder, so that volumes of one work from
  /// different sources land together; the engine's title when null.
  final String? bookTitle;
  final List<String> volumes;
  final bool merge;
  final bool traditional;

  /// Directory holding the engine's engine.json (see docs/engines.md).
  final String engineDir;
  final String workDir;
  final String libraryDir;

  const JobSpec({
    required this.source,
    required this.bookId,
    required this.bookTitle,
    required this.volumes,
    required this.merge,
    required this.traditional,
    required this.engineDir,
    required this.workDir,
    required this.libraryDir,
  });

  factory JobSpec.fromJson(Map<String, Object?> json) => JobSpec(
    source: json['source'] as String,
    bookId: json['bookId'] as int,
    bookTitle: json['bookTitle'] as String?,
    volumes: (json['volumes'] as List).cast<String>(),
    merge: json['merge'] as bool,
    traditional: json['traditional'] as bool,
    engineDir: json['engineDir'] as String,
    workDir: json['workDir'] as String,
    libraryDir: json['libraryDir'] as String,
  );

  Map<String, Object?> toJson() => {
    'source': source,
    'bookId': bookId,
    'bookTitle': bookTitle,
    'volumes': volumes,
    'merge': merge,
    'traditional': traditional,
    'engineDir': engineDir,
    'workDir': workDir,
    'libraryDir': libraryDir,
  };
}
