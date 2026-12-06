# Project instructions

Dart 3 service (shelf + sqlite3 + OpenCC CLI) wrapping bili_novel_packer. Overview, configuration and operations are in [README.md](README.md).

## Commands (no host Dart; use the dev image)

```bash
docker build -t bili-novel-server-dev -f docker/dev.Dockerfile docker
D='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v '"$PWD"':/app -w /app bili-novel-server-dev dart'
$D format . && $D analyze && $D test
docker build -t bili-novel-server:candidate . && docker run --rm bili-novel-server:candidate /app/bin/smoke
docker run --rm -v "$PWD":/app -w /app node:22-alpine node --check web/app.js
```

## Map

- `bin/server.dart`: HTTP server and hourly scheduler. `bin/job.dart`: one download (child process). `bin/smoke.dart`: post-build check.
- `lib/upstream/adapter.dart`: the **only** importer of `package:bili_novel_packer`.
- `lib/catalog/`: listing parser, normalization, search and indexer.
- `lib/epub/`: post-processing (OpenCC, language, media types, `<center>`).
- `lib/jobs/`: queue and child-process protocol.
- `lib/follow/`: update detection. `lib/update/`: upstream tag check.
- `lib/web/api.dart`: JSON API. `web/`: static UI, plain JS with no build step; `web/dev/mock.js` runs with `?mock`.

## Rules

- Never patch upstream. Keep upstream coupling inside `adapter.dart`, and fix upstream output in `lib/epub/` instead.
- Tests must not hit the network. Use `test/fixtures/`.
- Bump upstream only via `scripts/update.sh`.
