#!/usr/bin/env bash
# Runs `dart <args>` in the toolchain image (docker/dev.Dockerfile, rebuilt
# first: a cached build takes a second and keeps the image current), with the
# checkout mounted at /app and the pub cache in .dart_tool/pub-cache.
#   scripts/dart.sh test test/<file>
#   scripts/dart.sh --no-network test        # no network inside the container
#   scripts/dart.sh --user 1000:1000 run ...   # another uid:gid than the caller's
set -euo pipefail

usage="usage: scripts/dart.sh [--no-network] [--user UID:GID] <dart args>"
user="$(id -u):$(id -g)"
docker_args=()
while (( $# )); do
  case "$1" in
    --no-network) docker_args+=(--network none); shift ;;
    --user) user="${2:?$usage}"; shift 2 ;;
    *) break ;;
  esac
done
(( $# )) || { echo "$usage" >&2; exit 64; }
cd "$(dirname "$(readlink -f "$0")")/.."

image=lightnovel-epub-hub-dev
docker build -q -t "$image" -f docker/dev.Dockerfile docker >/dev/null
exec docker run --rm "${docker_args[@]}" -u "$user" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
  -v "$PWD":/app -w /app "$image" dart "$@"
