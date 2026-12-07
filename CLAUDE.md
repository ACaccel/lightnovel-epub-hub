# Project instructions

Dart 3 service (shelf + sqlite3 + OpenCC CLI) that drives download engines (bili_novel_packer for bilinovel, mojimoon/wenku8 in Python for wenku8). Overview, configuration and operations are in [README.md](README.md).

## Commands (no host Dart; use the dev image)

```bash
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
D='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v '"$PWD"':/app -w /app lightnovel-epub-hub-dev dart'
$D format . && $D analyze && $D test
docker build -t lightnovel-epub-hub:candidate . && docker run --rm lightnovel-epub-hub:candidate /app/bin/smoke
docker run --rm -v "$PWD":/app -w /app node:22-alpine node --check web/app.js
docker run --rm -v "$PWD":/repo zricethezav/gitleaks:v8.24.2 git /repo --gitleaks-ignore-path /repo/.gitleaksignore   # secrets in history
```

## Map

- `bin/server.dart`: HTTP server and hourly scheduler. `bin/job.dart`: one download (child process, drives an engine). `bin/smoke.dart`: post-build check of every engine. `bin/engine_bilinovel.dart`: the bilinovel engine.
- `engines/<id>/`: engine manifests and adapters; protocol in [docs/engines.md](docs/engines.md). `lib/engines/`: manifest, registry and subprocess client.
- `lib/upstream/adapter.dart`: the **only** importer of `package:bili_novel_packer`. `engines/wenku8/adapter.py`: the only code touching mojimoon/wenku8.
- `lib/sources/`: source registry and default-source preference.
- `lib/catalog/`: bilinovel listing indexer, wenku8 probe indexer, normalization, search, cross-source matching and volume alignment (`works.dart`).
- `lib/epub/`: post-processing (OpenCC, language, media types, `<center>`).
- `lib/library/`: library layout (`繁體/`, `简体/` roots, `script_layout.dart` migrates older layouts), file placement that keeps other sources and editions, script conversion.
- `lib/probe/`: pre-download probe queue and cache (engine `inspect`). `lib/text/script.dart`: the two scripts and their OpenCC configs.
- `lib/jobs/`: queue and child-process protocol.
- `lib/follow/`: update detection. `lib/update/`: upstream tag check.
- `lib/web/api.dart`: JSON API. `web/`: static UI, plain JS with no build step; `web/dev/mock.js` runs with `?mock`; `web/vendor/` holds opencc-js (MIT) for the 简体 UI.

## Rules

- Never patch upstream. Keep upstream coupling inside the engine adapters, and fix upstream output in `lib/epub/` instead.
- Engines only produce raw EPUBs; post-processing stays in `lib/epub/` for every source.
- Tests must not hit the network. Use `test/fixtures/` (engine fixtures live in `engines/<id>/fixtures/`, checked by `selftest`).
- Bump engines only via `scripts/update.sh <engine> <ref>`.
- English docs are authoritative. Translations: `README.zh-TW.md` and `README.zh-CN.md` beside `README.md`; `docs/zh-TW/` and `docs/zh-CN/` mirror `docs/` with the same file names. Update every language in the same change (zh-CN: OpenCC `tw2sp` from zh-TW, then mainland terms).
