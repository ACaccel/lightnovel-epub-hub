#!/usr/bin/env bash
# Refreshes seed/catalog.json.gz, the catalog snapshot a new installation
# starts from, out of this deployment's database (data/app.db, read only).
# Run it before a release and commit the result. See docs/operations.md.
#   scripts/export-catalog.sh
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")/.."
[[ -f data/app.db ]] || { echo "error: data/app.db not found" >&2; exit 1; }

docker build -q -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker >/dev/null
# As the owner of data/: reading a database in WAL mode needs its -shm file.
docker run --rm -u "$(stat -c %u:%g data)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
  -v "$PWD":/app -w /app lightnovel-epub-hub-dev \
  dart run tool/export_catalog_seed.dart data/app.db .dart_tool/catalog.json.gz
mkdir -p seed
mv .dart_tool/catalog.json.gz seed/catalog.json.gz
