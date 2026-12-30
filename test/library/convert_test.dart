import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/epub/postprocess.dart';
import 'package:lightnovel_epub_hub/library/convert.dart';
import 'package:lightnovel_epub_hub/text/script.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

List<int> _epub(String title, String body) {
  final a = Archive()
    ..add(ArchiveFile.bytes('mimetype', utf8.encode('application/epub+zip')))
    ..add(
      ArchiveFile.bytes(
        'META-INF/container.xml',
        utf8.encode(
          '<?xml version="1.0"?><container version="1.0" '
          'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
          '<rootfile full-path="OEBPS/content.opf" '
          'media-type="application/oebps-package+xml"/></rootfiles></container>',
        ),
      ),
    )
    ..add(
      ArchiveFile.bytes(
        'OEBPS/content.opf',
        utf8.encode(
          '<?xml version="1.0" encoding="utf-8"?>'
          '<package xmlns="http://www.idpf.org/2007/opf" version="2.0">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:title>$title</dc:title><dc:language>zh-CN</dc:language>'
          '</metadata><manifest/><spine/></package>',
        ),
      ),
    )
    ..add(
      ArchiveFile.bytes(
        'OEBPS/c1.xhtml',
        utf8.encode(
          '<?xml version="1.0" encoding="utf-8"?>'
          '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>$title'
          '</title></head><body><p>$body</p></body></html>',
        ),
      ),
    );
  return ZipEncoder().encodeBytes(a);
}

void main() {
  late Database db;
  late Directory library;

  setUp(() {
    db = openMemoryDatabase();
    library = Directory.systemTemp.createTempSync('convert_test');
  });

  tearDown(() {
    db.close();
    library.deleteSync(recursive: true);
  });

  test('a corrupt file fails without leaving a copy', () async {
    const path = '简体/龙与勇者/龙与勇者 第1卷.epub';
    File(p.join(library.path, path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('not an epub');
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, file_path, created_at, editions) '
      "VALUES ('bilinovel', 1, '龙与勇者', '第1卷', 'k1', 3, 'original', ?, ?, "
      "'tw')",
      [path, nowIso()],
    );

    await expectLater(
      convertLibraryFiles(
        db,
        library.path,
        [path],
        Script.traditional,
        sourceLabel: (s) => s,
      ),
      throwsA(
        isA<InvalidEpubException>().having(
          (e) => '$e',
          'message',
          '龙与勇者 第1卷.epub 不是有效的 EPUB：缺少 META-INF/container.xml',
        ),
      ),
    );
    expect(db.select("SELECT * FROM downloads WHERE variant = 'tw'"), isEmpty);
    expect(Directory(p.join(library.path, '繁體')).existsSync(), isFalse);
  });

  test('creates a Traditional copy of a Simplified file', () async {
    const path = '简体/龙与勇者/龙与勇者 第1卷.epub';
    File(p.join(library.path, path))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(_epub('龙与勇者', '这是一个关于龙的故事。'));
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, file_path, created_at, editions, '
      'images) VALUES '
      "('bilinovel', 1, '龙与勇者', '第1卷', 'k1', 3, 'original', ?, ?, 'tw', 2)",
      [path, nowIso()],
    );

    final created = await convertLibraryFiles(
      db,
      library.path,
      [path, path],
      Script.traditional,
      sourceLabel: (s) => s,
    );

    expect(created, 1);
    final row = db
        .select("SELECT * FROM downloads WHERE variant = 'tw'")
        .single;
    expect(row['file_path'], '繁體/龍與勇者/龍與勇者 第1卷.epub');
    expect(row['editions'], 'tw');
    expect(row['images'], 2);
    final out = ZipDecoder().decodeBytes(
      File(p.join(library.path, row['file_path'] as String)).readAsBytesSync(),
    );
    final chapter = utf8.decode(out.findFile('OEBPS/c1.xhtml')!.readBytes()!);
    expect(chapter, contains('這是一個關於龍的故事。'));

    // Already converted: nothing new.
    expect(
      await convertLibraryFiles(
        db,
        library.path,
        [row['file_path'] as String],
        Script.traditional,
        sourceLabel: (s) => s,
      ),
      0,
    );
  });

  test('removes stale .part files of a crashed conversion', () async {
    final folder = Directory(p.join(library.path, '繁體', '書'))
      ..createSync(recursive: true);
    final stale = File(p.join(folder.path, 'a.epub.part'))
      ..writeAsStringSync('x');
    stale.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 1)));
    final fresh = File(p.join(folder.path, 'b.epub.part'))
      ..writeAsStringSync('x');
    final numbered = File(p.join(folder.path, 'd.epub.3.part'))
      ..writeAsStringSync('x');
    numbered.setLastModifiedSync(
      DateTime.now().subtract(const Duration(days: 1)),
    );
    final book = File(p.join(folder.path, 'c.epub'))..writeAsStringSync('x');

    await convertLibraryFiles(
      db,
      library.path,
      const [],
      Script.traditional,
      sourceLabel: (s) => s,
    );

    expect(stale.existsSync(), isFalse);
    expect(numbered.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(book.existsSync(), isTrue);
  });

  const simplified = '简体/龙与勇者/龙与勇者 第1卷.epub';
  const traditional = '繁體/龍與勇者/龍與勇者 第1卷.epub';

  void addSimplified() {
    File(p.join(library.path, simplified))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(_epub('龙与勇者', '这是一个关于龙的故事。'));
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, file_path, created_at, editions) '
      "VALUES ('bilinovel', 1, '龙与勇者', '第1卷', 'k1', 3, 'original', ?, ?, "
      "'tw')",
      [simplified, nowIso()],
    );
  }

  Future<int> convert() => convertLibraryFiles(
    db,
    library.path,
    [simplified],
    Script.traditional,
    sourceLabel: (s) => s,
  );

  test('keeps a file that took the name during the conversion', () async {
    addSimplified();
    var finished = false;
    final conversion = convert().whenComplete(() => finished = true);
    // The folder appears once the name was chosen, right before the
    // conversion itself, which takes far longer than one poll.
    final folder = Directory(p.join(library.path, p.dirname(traditional)));
    while (!folder.existsSync() && !finished) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(finished, isFalse, reason: 'too late to take the name');
    File(p.join(library.path, traditional)).writeAsStringSync('other source');
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, file_path, created_at, editions) '
      "VALUES ('wenku8', 2, '龍與勇者', '第1卷', 'w1', 3, 'tw', ?, ?, 'tw')",
      [traditional, nowIso()],
    );

    expect(await conversion, 1);
    const labelled = '繁體/龍與勇者/龍與勇者 第1卷［台版・bilinovel］.epub';
    expect(
      File(p.join(library.path, traditional)).readAsStringSync(),
      'other source',
    );
    expect(File(p.join(library.path, labelled)).existsSync(), isTrue);
    expect(
      {
        for (final r in db.select(
          "SELECT source, file_path FROM downloads WHERE variant = 'tw'",
        ))
          r['source']: r['file_path'],
      },
      {'wenku8': traditional, 'bilinovel': labelled},
    );
  });

  test('publishes nothing when the source was replaced meanwhile', () async {
    addSimplified();
    var finished = false;
    final conversion = convert().whenComplete(() => finished = true);
    final folder = Directory(p.join(library.path, p.dirname(traditional)));
    while (!folder.existsSync() && !finished) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(finished, isFalse, reason: 'too late to replace the source');
    // What a download of the same volume does: new records for the path.
    final source =
        db
                .select(
                  "SELECT file_path FROM downloads WHERE variant = 'original'",
                )
                .first['file_path']
            as String;
    db.execute('DELETE FROM downloads WHERE file_path = ?', [source]);
    db.execute(
      'INSERT INTO downloads (source, book_id, book_title, volume_name, '
      'volume_key, chapter_count, variant, file_path, created_at, editions) '
      "VALUES ('bilinovel', 1, '龙与勇者', '第1卷', 'k2', 4, 'original', ?, ?, '')",
      [source, nowIso()],
    );

    expect(await conversion, 0);
    expect(db.select("SELECT 1 FROM downloads WHERE variant = 'tw'"), isEmpty);
    expect(folder.existsSync(), isFalse);
  });

  test('concurrent conversions of one file leave one copy', () async {
    addSimplified();

    // Several at once, so that their writes overlap.
    final results = await Future.wait([for (var i = 0; i < 6; i++) convert()]);
    expect(results, everyElement(1));

    final folder = Directory(p.join(library.path, p.dirname(traditional)));
    expect(folder.listSync().map((f) => p.basename(f.path)), [
      p.basename(traditional),
    ]);
    expect(
      db
          .select("SELECT file_path FROM downloads WHERE variant = 'tw'")
          .single['file_path'],
      traditional,
    );
  });
}
