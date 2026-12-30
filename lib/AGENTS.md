# lib/

- `config.dart`: every environment variable, read and checked once at startup (`Config.read`); the job process and smoke test reuse its readers.
- `engines/`: manifest, registry and subprocess client for `engines/<id>/`; `protocol.dart` also holds `EngineException` (with the protocol's `code`), `isRateLimit` and the app-wide `errorText`.
- `upstream/adapter.dart`: the **only** importer of `package:bili_novel_packer` (enforced by `test/upstream/import_boundary_test.dart`).
- `db.dart`: schema, migrations, the one shared connection, the `kv` table helpers (`kvGet`/`kvSet`/`kvDelete`) and `escapeLike`.
- `sources/`: source registry (`sources.dart`: label, referer, `domains`, book URL) and `preference.dart` (default source, `recommendSource`).
- `catalog/`: `indexer.dart` + `listing_parser.dart` (bilinovel listing crawl), `probe_indexer.dart` (wenku8 id probe), `source_indexer.dart` (indexer interface, shared run state `IndexRun`), `normalize.dart`, `search.dart`, `book_ref.dart` (book URL parser), `work_key.dart` (title key and alias rules), `web_novel.dart` (`isWebNovel`), `seed.dart` (shipped catalog snapshot: export, first-run import), `works.dart` (cross-source matching, volume alignment).
- `epub/`: post-processing: `postprocess.dart` (OpenCC, language, media types, `<center>`), `layout.dart`, `quality.dart` (edition and credit line), `cover_match.dart`, `cover.dart` (embedded cover, for OPDS), `script_detect.dart`, `file_name.dart`, `image_type.dart` (image type sniffing), `href.dart` (href decoding).
- `library/`: `location.dart` (library folder; movable in the Windows build), `folder_names.dart` (book folder and file names in a script; the `繁體/`, `简体/` roots are `Script.root` in `text/script.dart`), `script_layout.dart` (migrates older layouts), `placement.dart` (file identity; keeps other sources and editions), `convert.dart` (script conversion of finished files), `quality_backfill.dart` (analysis of older files), `download_record.dart` (the one writer of `downloads` rows, `recordedLibraryFiles`, `safeLibraryPath`), `library_listing.dart` (`LibraryListing`: the listing and files the API and OPDS serve), `library_book.dart` (its types: `LibraryBook`, `LibraryFile`), `zip_names.dart` (ZIP entry names within the 260-byte limit).
- `probe/`: pre-download probe queue and cache (engine `inspect`).
- `transfer/`: export and import of the database and library files (settings dialog).
- `text/`: `script.dart` (the two scripts and their OpenCC configs), `opencc.dart` (OpenCC CLI wrapper), `display_text.dart` (cached display conversion).
- `health/`: source health (daily known-book check plus outcome reports from jobs, probes, indexers).
- `jobs/`: queue and child-process protocol; `job_status.dart` (the `jobs.status` values and transitions); `process_tree.dart` ends a job's process tree (taskkill on Windows).
- `follow/`: update detection.
- `update/`: upstream version check per engine (`upstream_check.dart`), `app_update.dart` (Windows self-update; the swap is `packaging/windows/app/Updater.cs`).
- `web/`: `api.dart` (JSON API), `main_handler.dart` (the main port's handler order: API, OPDS, web UI), `opds.dart` (OPDS 1.2 catalog per script root), `settle.dart` (time-limited parallel lookups), `static_files.dart` (cache and security headers (CSP) for `web/`), `host_check.dart` (`Host` check against loopback names and `ALLOWED_HOSTS`, main port of every build), `reader_port.dart` (optional read-only port for readers on the local network: catalog and files only, `OPDS_PORT`).
- `bundle.dart`: Windows portable-folder detection and its defaults.

The server is one isolate with one SQLite connection: put work that blocks for long into a child process or `Isolate.run` (docs/architecture.md, 限制).
