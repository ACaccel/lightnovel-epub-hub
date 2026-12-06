/// Marks stdout lines of the job process that carry JSON events.
const eventPrefix = '@@BNS-EVENT ';

/// Input of one job process, written to a JSON file by the server.
class JobSpec {
  final int bookId;
  final List<String> volumes;
  final bool merge;
  final bool chapterTitle;
  final bool traditional;
  final String workDir;
  final String libraryDir;

  const JobSpec({
    required this.bookId,
    required this.volumes,
    required this.merge,
    required this.chapterTitle,
    required this.traditional,
    required this.workDir,
    required this.libraryDir,
  });

  factory JobSpec.fromJson(Map<String, Object?> json) => JobSpec(
    bookId: json['bookId'] as int,
    volumes: (json['volumes'] as List).cast<String>(),
    merge: json['merge'] as bool,
    chapterTitle: json['chapterTitle'] as bool,
    traditional: json['traditional'] as bool,
    workDir: json['workDir'] as String,
    libraryDir: json['libraryDir'] as String,
  );

  Map<String, Object?> toJson() => {
    'bookId': bookId,
    'volumes': volumes,
    'merge': merge,
    'chapterTitle': chapterTitle,
    'traditional': traditional,
    'workDir': workDir,
    'libraryDir': libraryDir,
  };
}
