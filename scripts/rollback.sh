#!/usr/bin/env bash
# Switches the service back to the image that ran before the last update.
# The pubspec bump commit is left in place; revert it with `git revert` if the
# new upstream version should not be retried.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."

if ! docker image inspect lightnovel-epub-hub:previous >/dev/null 2>&1; then
  echo "error: no previous image to roll back to" >&2
  exit 1
fi
docker tag lightnovel-epub-hub:current lightnovel-epub-hub:rolled-back
docker tag lightnovel-epub-hub:previous lightnovel-epub-hub:current
docker compose up -d --no-build
echo "rolled back; the replaced image is tagged lightnovel-epub-hub:rolled-back"
