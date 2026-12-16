# Project instructions

Dart 3 service (shelf + sqlite3 + OpenCC CLI) that drives download engines (bili_novel_packer for bilinovel, mojimoon/wenku8 in Python for wenku8). Overview in [README.md](README.md).

## Commands (Docker only; no host Dart)

```bash
scripts/check.sh   # every check; CI runs it with --ci (dart format then only verifies)
scripts/test-web.sh   # only the browser tests of web/
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart test test/<file>   # one test file; check.sh builds the image
scripts/third-party-notices.sh   # after changing dependencies; refreshes THIRD_PARTY_NOTICES
scripts/export-catalog.sh   # before a release; refreshes seed/catalog.json.gz from data/app.db
scripts/deploy.sh   # candidate image, smoke test, then switches the running service (restarts it; only when asked)
```

`check.sh` covers Dart format/analyze/test, Biome (`web/`), ruff (Python), shellcheck, actionlint, the browser tests, gitleaks, and an image build with the offline smoke test. Tool versions are pinned in the script.

Releases: an annotated `vX.Y.Z` tag on `main` makes CI publish the Windows zip ([operations](docs/operations.md#發布版本)). The tag message is the release note, in Traditional Chinese; there is no `CHANGELOG.md`.

## Map

- `bin/`: `server.dart` (HTTP server, hourly scheduler), `job.dart` (one download, a child process driving an engine), `smoke.dart` (post-build check of every engine), `engine_bilinovel.dart` (the bilinovel engine).
- `lib/`: server and job code, one folder per component; file map in [lib/AGENTS.md](lib/AGENTS.md).
- `engines/<id>/`: engine manifests and adapters; protocol in [docs/engines.md](docs/engines.md).
- `web/`: static UI; read [docs/agents/web.md](docs/agents/web.md) before changing it.
- `packaging/windows/` + `scripts/build-windows.ps1`: the Windows zip; rules in [packaging/windows/AGENTS.md](packaging/windows/AGENTS.md).
- `test/`: Dart tests mirror `lib/`; helpers and browser tests in [test/AGENTS.md](test/AGENTS.md).
- `seed/catalog.json.gz`: catalog snapshot a new installation starts from; written only by `scripts/export-catalog.sh` (`tool/export_catalog_seed.dart`).
- `scripts/`: check, deploy, rollback, engine update, notices, catalog snapshot.

## Docs

- [docs/architecture.md](docs/architecture.md): read before changing component boundaries, data flow, library layout or the web panel; check its 關鍵決策 (key decisions) section first.
- [docs/operations.md](docs/operations.md): read before changing configuration variables, Docker or compose files, `scripts/`, or the deploy and rollback flow.
- [docs/engines.md](docs/engines.md): read before adding or changing an engine. [docs/sources.md](docs/sources.md): read before adding a source.

## Rules

- Never patch upstream. Keep upstream coupling inside the engine adapters (`lib/upstream/adapter.dart`, `engines/wenku8/adapter.py`), and fix upstream output in `lib/epub/` instead.
- Engines only produce raw EPUBs; post-processing stays in `lib/epub/` for every source.
- Library paths stored in the database use `/` (`p.posix`) on every platform.
- Tests must not hit the network. Use `test/fixtures/` (engine fixtures live in `engines/<id>/fixtures/`, checked by `selftest`).
- Bump engines only via `scripts/update.sh <engine> <ref>`.
- Human docs are written in Traditional Chinese (Taiwan) and that version is authoritative: `README.md` and `docs/*.md`. The only translation is Simplified Chinese, under `docs/zh-CN/`: `README.md` there for the root one, and the files of `docs/` under the same names; update it in the same change (OpenCC `tw2sp`, then mainland terms). No English human docs.
