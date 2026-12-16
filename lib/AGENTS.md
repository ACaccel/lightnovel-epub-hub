# lib/

- `engines/`: manifest, registry and subprocess client for `engines/<id>/`.
- `upstream/adapter.dart`: the **only** importer of `package:bili_novel_packer` (enforced by `test/upstream/import_boundary_test.dart`).
- `db.dart`: schema, migrations, the one shared connection.
- `sources/`: source registry and default-source preference.
- `catalog/`: `indexer.dart` + `listing_parser.dart` (bilinovel listing crawl), `probe_indexer.dart` (wenku8 id probe), `source_indexer.dart` (indexer interface and status), `normalize.dart`, `search.dart`, `book_ref.dart` (book URL parser), `work_key.dart` (title key and alias rules), `seed.dart` (shipped catalog snapshot: export, first-run import), `works.dart` (cross-source matching, volume alignment).
- `epub/`: post-processing: `postprocess.dart` (OpenCC, language, media types, `<center>`), `layout.dart`, `quality.dart` (edition and credit line), `cover_match.dart`, `cover.dart` (embedded cover, for OPDS), `script_detect.dart`, `file_name.dart`, `href.dart` (href decoding).
- `library/`: `location.dart` (library folder; movable in the Windows build), `folder_names.dart` (`繁體/`, `简体/` roots and names), `script_layout.dart` (migrates older layouts), `placement.dart` (file identity; keeps other sources and editions), `convert.dart` (script conversion of finished files), `quality_backfill.dart`, `zip_names.dart` (ZIP entry names within the 260-byte limit).
- `probe/`: pre-download probe queue and cache (engine `inspect`).
- `transfer/`: export and import of the database and library files (settings dialog).
- `text/`: `script.dart` (the two scripts and their OpenCC configs), `opencc.dart` (OpenCC CLI wrapper), `display_text.dart` (cached display conversion).
- `health/`: source health (daily known-book check plus outcome reports from jobs, probes, indexers).
- `jobs/`: queue and child-process protocol; `process_tree.dart` ends a job's process tree (taskkill on Windows).
- `follow/`: update detection.
- `update/`: upstream tag check, `app_update.dart` (Windows self-update; the swap is `packaging/windows/app/Updater.cs`).
- `web/`: `api.dart` (JSON API), `opds.dart` (OPDS 1.2 catalog per script root), `settle.dart` (time-limited parallel lookups), `static_files.dart` (cache and security headers (CSP) for `web/`), `host_check.dart` (loopback `Host` check, Windows build only), `reader_port.dart` (optional read-only port for readers on the local network: catalog and files only, `OPDS_PORT`).
- `bundle.dart`: Windows portable-folder detection and its defaults.

The server is one isolate with one SQLite connection: put work that blocks for long into a child process.
