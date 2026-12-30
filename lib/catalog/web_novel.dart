import 'package:sqlite3/sqlite3.dart';

/// Whether [source] files the book under its web novels (`books.web`).
bool isWebNovel(Database db, String source, int bookId) => db.select(
  'SELECT 1 FROM books WHERE source = ? AND id = ? AND web = 1',
  [source, bookId],
).isNotEmpty;
