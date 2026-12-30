import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../epub/quality.dart';
import '../text/display_text.dart';
import 'folder_names.dart';
import 'library_book.dart';

/// What the library holds, read from the `downloads` records: the listing
/// the web UI and the reader catalog show, and the files behind it.
class LibraryListing {
  final Database db;
  final DisplayText display;

  /// The folder the files are in now; it can move in the Windows build.
  final String Function() libraryDir;

  /// A source's display name.
  final String Function(String source) sourceLabel;

  LibraryListing(
    this.db, {
    required this.display,
    required this.libraryDir,
    required this.sourceLabel,
  });

  /// The library as one entry per book folder, newest files first. Names
  /// read from the sites are shown in Traditional script unless
  /// [traditional] is false, which keeps them as the sites wrote them
  /// (Simplified) for the 简体 library.
  Future<List<LibraryBook>> books({bool traditional = true}) async {
    final rows = db.select(
      'SELECT MIN(id) id, source, book_id, book_title, file_path, variant, '
      'merged, file_size, MAX(created_at) created_at, MAX(editions) editions, '
      'MAX(edition_inferred) edition_inferred, MAX(sources) sources, MAX(images) images, '
      'MAX(missing_images) missing_images, '
      "GROUP_CONCAT(volume_name, '\u0001') volumes "
      'FROM downloads GROUP BY file_path ORDER BY created_at DESC',
    );
    // Books removed from the site index have no author; they still list.
    final authors = {
      for (final r in db.select(
        'SELECT source, id, author FROM books WHERE (source, id) IN '
        '(SELECT DISTINCT source, book_id FROM downloads)',
      ))
        '${r['source']}:${r['id']}': r['author'] as String,
    };
    final tw = traditional
        ? await display.lookup([
            ...authors.values,
            for (final r in rows) ...[
              r['book_title'] as String?,
              ...(r['volumes'] as String).split('\u0001'),
            ],
          ])
        : (String s) => s;
    // One entry per book folder of a script root: volumes of one work
    // downloaded from different sources share it.
    final byFolder = <String, LibraryBook>{};
    for (final r in rows) {
      final path = r['file_path'] as String;
      final source = r['source'] as String;
      final parts = p.posix.split(path);
      final key = p.posix.joinAll(parts.take(parts.length - 1));
      final ref = '$source:${r['book_id']}';
      final book = byFolder.putIfAbsent(
        key,
        () => LibraryBook(
          key: key,
          script: r['variant'] as String,
          source: source,
          bookId: r['book_id'] as int,
          bookTitle: bookFolderOf(path),
          refs: [],
          author: switch (authors[ref]) {
            final author? => tw(author),
            null => null,
          },
          files: [],
        ),
      );
      if (!book.refs.contains(ref)) book.refs.add(ref);
      book.files.add(
        LibraryFile(
          id: r['id'] as int,
          source: source,
          sourceLabel: sourceLabel(source),
          volumes: [
            for (final v in (r['volumes'] as String).split('\u0001')) tw(v),
          ],
          variant: r['variant'] as String,
          merged: r['merged'] == 1,
          size: r['file_size'] as int,
          createdAt: r['created_at'] as String,
          quality: downloadQualityJson(r),
          name: p.posix.basenameWithoutExtension(path),
          path: path,
        ),
      );
    }
    return byFolder.values.toList();
  }

  /// The quality signals of a `downloads` row as the API reports them;
  /// null when the file has not been analysed yet.
  static Map<String, Object?>? downloadQualityJson(Row r) {
    if (r['images'] == null) return null;
    return {
      'editions': [
        for (final e in parseEditions(r['editions'] as String)) e.code,
      ],
      // Inferred from a fan translator's credit, not named by the file.
      'editionInferred': r['edition_inferred'] == 1,
      'sources': decodeSources(r['sources'] as String?),
      'images': r['images'],
      'missingImages': r['missing_images'] ?? 0,
    };
  }

  /// The library file at [rel], a stored path, or null when the path leads
  /// out of the library folder. Imports refuse such rows; this keeps one
  /// that got into the database another way from reaching other files.
  File? file(String rel) {
    final root = p.normalize(p.absolute(libraryDir()));
    final path = p.normalize(p.join(root, rel));
    return p.isWithin(root, path) ? File(path) : null;
  }

  /// The stored path of the file that download record [id] belongs to.
  String? pathOf(int id) {
    final rows = db.select('SELECT file_path FROM downloads WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : rows.first['file_path'] as String;
  }
}
