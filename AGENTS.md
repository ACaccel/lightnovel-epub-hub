# Project instructions

Dart 3 service (shelf + sqlite3 + OpenCC CLI) that drives download engines (bili_novel_packer for bilinovel, mojimoon/wenku8 in Python for wenku8). Overview in [README.md](README.md).

## Commands (no host Dart; use the dev image)

```bash
# CI (.github/workflows/ci.yml) runs these on every push except actionlint; its smoke uses --offline
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
D='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v '"$PWD"':/app -w /app lightnovel-epub-hub-dev dart'
$D pub get --enforce-lockfile && $D format . && $D analyze && $D test
docker build -t lightnovel-epub-hub:candidate . && docker run --rm lightnovel-epub-hub:candidate /app/bin/smoke
docker run --rm -v "$PWD":/app -w /app node:22-alpine node --check web/app.js
scripts/test-web.sh   # browser tests of web/ on mock data (test/browser/)
docker run --rm -v "$PWD":/repo zricethezav/gitleaks:v8.24.2 git /repo --gitleaks-ignore-path /repo/.gitleaksignore   # secrets in history
docker run --rm -v "$PWD":/repo -w /repo rhysd/actionlint:1.7.7   # after editing .github/workflows/
scripts/third-party-notices.sh   # after changing dependencies; refreshes THIRD_PARTY_NOTICES
scripts/deploy.sh   # candidate image, smoke test, then switches the running service (restarts it; only when asked)
```

On Windows (CI job `windows`, or the test VM): `scripts/test-windows-update.ps1` runs the updater's swap and rollback against fabricated folders.

Releases: an annotated `vX.Y.Z` tag on `main` makes CI publish the Windows zip ([operations](docs/operations.md#發布版本)). Push tags only when the user asks.

## Map

- `bin/server.dart`: HTTP server and hourly scheduler. `bin/job.dart`: one download (child process, drives an engine). `bin/smoke.dart`: post-build check of every engine. `bin/engine_bilinovel.dart`: the bilinovel engine.
- `engines/<id>/`: engine manifests and adapters; protocol in [docs/engines.md](docs/engines.md). `lib/engines/`: manifest, registry and subprocess client.
- `lib/upstream/adapter.dart`: the **only** importer of `package:bili_novel_packer`. `engines/wenku8/adapter.py`: the only code touching mojimoon/wenku8.
- `lib/db.dart`: schema, migrations, the one shared connection.
- `lib/sources/`: source registry and default-source preference.
- `lib/catalog/`: `indexer.dart` + `listing_parser.dart` (bilinovel listing crawl), `probe_indexer.dart` (wenku8 id probe), `source_indexer.dart` (indexer interface and status), `normalize.dart`, `search.dart`, `book_ref.dart` (book URL parser), `work_key.dart` (title key and alias rules), `works.dart` (cross-source matching, volume alignment).
- `lib/epub/`: post-processing: `postprocess.dart` (OpenCC, language, media types, `<center>`), `layout.dart`, `quality.dart` (edition and credit line), `cover_match.dart`, `cover.dart` (embedded cover, for OPDS), `script_detect.dart`, `file_name.dart`, `href.dart` (href decoding).
- `lib/library/`: `location.dart` (library folder; movable in the Windows build), `folder_names.dart` (`繁體/`, `简体/` roots and names), `script_layout.dart` (migrates older layouts), `placement.dart` (file identity; keeps other sources and editions), `convert.dart` (script conversion of finished files), `quality_backfill.dart`, `zip_names.dart` (ZIP entry names within the 260-byte limit).
- `lib/probe/`: pre-download probe queue and cache (engine `inspect`).
- `lib/transfer/`: export and import of the database and library files (settings dialog).
- `lib/text/`: `script.dart` (the two scripts and their OpenCC configs), `opencc.dart` (OpenCC CLI wrapper), `display_text.dart` (cached display conversion).
- `lib/health/`: source health (daily known-book check plus outcome reports from jobs, probes, indexers).
- `lib/jobs/`: queue and child-process protocol; `process_tree.dart` ends a job's process tree (taskkill on Windows). `lib/follow/`: update detection. `lib/update/`: upstream tag check, `app_update.dart` (Windows self-update; the swap is `packaging/windows/app/Updater.cs`).
- `lib/web/`: `api.dart` (JSON API), `opds.dart` (OPDS 1.2 catalog per script root), `settle.dart` (time-limited parallel lookups), `static_files.dart` (cache and security headers (CSP) for `web/`), `host_check.dart` (loopback `Host` check, Windows build only), `reader_port.dart` (optional read-only port for readers on the local network: catalog and files only, `OPDS_PORT`).
- `lib/bundle.dart`: Windows portable-folder detection and its defaults. `scripts/build-windows.ps1` + `packaging/windows/`: the Windows zip; `packaging/windows/app/` is the C# WebView2 app window (`bin\server.exe --shell`). CI job `windows`; build in a Windows VM or CI, never on the Linux host.
- `test/support/`: shared test helpers (`dartProgram` compiles fake engines and jobs that run on both platforms; no shell scripts in tests). `test/jobs/job_test.dart` runs `bin/job.dart` against a stand-in engine.
- `web/`: static UI, plain JS with no build step; `web/dev/mock.js` runs with `?mock`; `web/vendor/` holds opencc-js (MIT) for the 简体 UI. The book panel never reflows the page (`body.has-panel` in `web/app.css`).

## Docs

- [docs/architecture.md](docs/architecture.md): read before changing component boundaries, data flow, library layout or the web panel; check its 關鍵決策 (key decisions) section first.
- [docs/operations.md](docs/operations.md): read before changing configuration variables, Docker or compose files, `scripts/`, or the deploy and rollback flow.
- [docs/engines.md](docs/engines.md): read before adding or changing an engine. [docs/sources.md](docs/sources.md): read before adding a source.
- Update the matching doc in the same change as the code.

## Rules

- Never patch upstream. Keep upstream coupling inside the engine adapters, and fix upstream output in `lib/epub/` instead.
- Engines only produce raw EPUBs; post-processing stays in `lib/epub/` for every source.
- Library paths stored in the database use `/` (`p.posix`) on every platform.
- Tests must not hit the network. Use `test/fixtures/` (engine fixtures live in `engines/<id>/fixtures/`, checked by `selftest`).
- Bump engines only via `scripts/update.sh <engine> <ref>`.
- Human docs are written in Traditional Chinese (Taiwan) and that version is authoritative: `README.md` and `docs/*.md`. The only translation is Simplified Chinese, under `docs/zh-CN/`: `README.md` there for the root one, and the files of `docs/` under the same names; update it in the same change (OpenCC `tw2sp`, then mainland terms). No English human docs. Release notes (tag messages) are in Traditional Chinese. Code, comments, commit messages and agent docs (this file) stay in English.
