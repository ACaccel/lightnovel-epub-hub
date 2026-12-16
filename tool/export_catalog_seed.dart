// Writes the catalog snapshot shipped with the program from a database:
//   dart run tool/export_catalog_seed.dart data/app.db seed/catalog.json.gz
// Run through scripts/export-catalog.sh.
import 'dart:io';

import 'package:lightnovel_epub_hub/catalog/seed.dart';
import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: export_catalog_seed <app.db> <out.json.gz>');
    exit(64);
  }
  // Read-only: the running service keeps its database.
  final db = sqlite3.open(args[0], mode: OpenMode.readOnly);
  try {
    final counts = exportCatalogSeed(db, File(args[1]));
    if (counts.isEmpty) {
      stderr.writeln('error: ${args[0]} has no books');
      exit(1);
    }
    for (final e in counts.entries) {
      stdout.writeln('${e.key}: ${e.value} books');
    }
    stdout.writeln('${args[1]}: ${File(args[1]).lengthSync()} bytes');
  } finally {
    db.close();
  }
}
