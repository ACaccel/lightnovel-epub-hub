# Project instructions

Dart 3 service (shelf + sqlite3 + OpenCC CLI) that drives download engines (bili_novel_packer for bilinovel, mojimoon/wenku8 in Python for wenku8). Overview in [README.md](README.md).

## Commands (Docker, plus host python3 for the notices; no host Dart)

```bash
scripts/check.sh   # every check; CI runs it with --ci (dart format then only verifies)
scripts/test-web.sh   # only the browser tests of web/
scripts/dart.sh test test/<file>   # one test file; dart.sh runs any dart command in the dev image (builds it first)
scripts/gitleaks.sh [--staged]   # secret scan of the history, or of the staged changes
git config core.hooksPath .githooks   # once per clone: the pre-commit hook runs gitleaks.sh --staged
scripts/third-party-notices.sh   # after changing pubspec.lock; refreshes THIRD_PARTY_NOTICES (check.sh fails while stale)
scripts/export-catalog.sh   # before a release; refreshes seed/catalog.json.gz from data/app.db
scripts/deploy.sh   # candidate image, smoke test, then switches the running service (restarts it; only when asked)
```

`check.sh` covers: one Dart version in both Dockerfiles and ci.yml, heading parity of every `docs/zh-CN/` translation, Dart format/analyze/test (no network), the notices check, Biome (`web/`), ruff (Python), shellcheck, actionlint, the browser tests, gitleaks, and an image build with the offline smoke test (no network). Tool images are pinned by digest in `check.sh`, `test-web.sh` and `gitleaks.sh`; the Dart image in `Dockerfile` and `docker/dev.Dockerfile`. The Windows checks run only in CI (`scripts/check-windows.ps1`); nothing Windows-side can be built on this host.

Releases: `CHANGELOG.md` is the source of the release notes, in Traditional Chinese, newest first, one `## vX.Y.Z` heading per version with the date on the next line; unreleased changes go under `## 未發布`. The annotated tag `vX.Y.Z` on `main` copies its version's section as the message; CI refuses to publish without the tag on `main` and the heading ([operations](docs/operations.md#發布版本)).

## Map

- `bin/`: `server.dart` (HTTP server, hourly scheduler), `job.dart` (one download, a child process driving an engine), `smoke.dart` (post-build check of every engine), `engine_bilinovel.dart` (the bilinovel engine).
- `lib/`: server and job code, one folder per component; file map in [lib/AGENTS.md](lib/AGENTS.md).
- `engines/<id>/`: engine manifests and adapters; protocol in [docs/engines.md](docs/engines.md).
- `web/`: static UI; read [docs/agents/web.md](docs/agents/web.md) before changing it.
- `packaging/windows/` + `scripts/build-windows.ps1`: the Windows zip; rules in [packaging/windows/AGENTS.md](packaging/windows/AGENTS.md).
- `test/`: Dart tests by `lib/` component; helpers and browser tests in [test/AGENTS.md](test/AGENTS.md).
- `seed/catalog.json.gz`: catalog snapshot a new installation starts from; written only by `scripts/export-catalog.sh` (`tool/export_catalog_seed.dart`).
- `scripts/`: check, deploy, rollback, engine update, notices, catalog snapshot; `dart.sh` (Dart in the dev image), `gitleaks.sh`, `check-windows.ps1` (the CI windows job), `lib/service.sh` (shared by deploy and rollback).
- `.githooks/pre-commit`: secret scan of staged changes.
- `CHANGELOG.md`: release notes (see Releases).

## Docs

- [docs/architecture.md](docs/architecture.md): read before changing component boundaries, data flow, library layout or the web panel; check its 關鍵決策 (key decisions) section first.
- [docs/operations.md](docs/operations.md): read before changing configuration variables, Docker or compose files, `scripts/`, or the deploy and rollback flow.
- [docs/engines.md](docs/engines.md): read before adding or changing an engine. [docs/sources.md](docs/sources.md): read before adding a source.

## Rules

- Never patch upstream. Keep upstream coupling inside the engine adapters (`lib/upstream/adapter.dart`, `engines/wenku8/adapter.py`); fix upstream output there or in `lib/epub/`.
- Engines only produce raw EPUBs; post-processing stays in `lib/epub/` for every source.
- Library paths stored in the database use `/` (`p.posix`) on every platform.
- Tests must not hit the network. Use `test/fixtures/` (engine fixtures live in `engines/<id>/fixtures/`, checked by `selftest`).
- Bump engines only via `scripts/update.sh <engine> <ref>`.
- Human docs are written in Traditional Chinese (Taiwan) and that version is authoritative: `README.md`, `CHANGELOG.md` and `docs/*.md`. The only translation is Simplified Chinese, under `docs/zh-CN/` (`README.md` and `CHANGELOG.md` there for the root ones, the files of `docs/` under the same names), and `packaging/windows/README.zh-CN.txt` for `README.txt`. Update it in the same change: OpenCC `tw2sp`, then mainland terms (job 任务, UI 界面, command 命令, config file 配置文件, transaction 事务, “” quotes). No English human docs.
- The script labels keep their own script in every language: 繁體 and 简体 (as in the library roots `繁體/` and `简体/`), so zh-TW text writes 简体 and zh-CN text writes 繁體.

## Glossary

- **engine**: a wrapped upstream tool in `engines/<id>/`, run as a child process through the protocol in docs/engines.md.
- **source**: a site (`bilinovel`, `wenku8`), registered in `lib/sources/sources.dart`; the first engine (by id) listing it serves it.
- **probe**: the engine `probe` command, an id-by-id catalog walk (`ProbeIndexer`). **inspect**: the pre-download sampling of volumes; `lib/probe/`, the `probes` table and the UI's 探查 mean inspect.
- **script** / **variant**: 繁體 or 简体 (`Script` in `lib/text/script.dart`); the stored variant code is `tw` for 繁體 and `original` for 简体 (the sites' own text). The library JSON's `script` key holds the variant code.
- **edition**: 台版, 網譯 or web版 (`Edition` in `lib/epub/quality.dart`), read from credit lines.
- **work**: one title across sources (`lib/catalog/works.dart`); a **book** is one source's entry of it.
- **job**: one download, a row of `jobs`, run by one `bin/job.dart` process.
