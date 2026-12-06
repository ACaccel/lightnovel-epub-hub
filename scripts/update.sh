#!/usr/bin/env bash
# Bumps bili_novel_packer to an upstream tag, builds and smoke-tests a
# candidate image, and only then swaps it in and commits the bump.
#   scripts/update.sh v0.2.53
set -euo pipefail

ref="${1:?usage: scripts/update.sh <upstream-tag>}"
[[ "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: tag must look like v1.2.3" >&2; exit 64; }
cd "$(dirname "$(readlink -f "$0")")/.."

if [[ -n "$(git status --porcelain -- pubspec.yaml pubspec.lock)" ]]; then
  echo "error: pubspec.yaml/pubspec.lock have uncommitted changes" >&2
  exit 1
fi
current="$(sed -n 's/^      ref: \(v[0-9.]*\)$/\1/p' pubspec.yaml)"
[[ "$current" == "$ref" ]] && { echo "already on $ref"; exit 0; }

restore() { git checkout -- pubspec.yaml pubspec.lock; echo "update aborted; still on $current" >&2; }
trap restore ERR

echo "==> pubspec: $current -> $ref"
sed -i "s/^      ref: $current\$/      ref: $ref/" pubspec.yaml
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
  -v "$PWD":/app -w /app dart:stable dart pub get >/dev/null

echo "==> building candidate image (adapter compile errors stop here)"
docker build -q -t bili-novel-server:candidate . >/dev/null

echo "==> smoke test"
docker run --rm bili-novel-server:candidate /app/bin/smoke

echo "==> switching service"
if docker image inspect bili-novel-server:current >/dev/null 2>&1; then
  docker tag bili-novel-server:current bili-novel-server:previous
fi
docker tag bili-novel-server:candidate "bili-novel-server:$ref"
docker tag bili-novel-server:candidate bili-novel-server:current
docker compose up -d --no-build
trap - ERR

git add pubspec.yaml pubspec.lock
git commit -q -m "chore(deps): bump bili_novel_packer to $ref"
echo "==> done: running $ref (rollback: scripts/rollback.sh). Push with: git push"
