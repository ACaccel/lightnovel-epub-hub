#!/usr/bin/env bash
# Pins an engine's upstream to a new ref, builds and smoke-tests a candidate
# image (every engine's selftest and a live lookup), and only then swaps it
# in and commits the pin. See docs/engines.md.
#   scripts/update.sh bilinovel v0.2.53     # Dart engine: tag in pubspec.yaml
#   scripts/update.sh wenku8 <commit>       # Python engine: ref in engine.json
set -euo pipefail

engine="${1:?usage: scripts/update.sh <engine> <ref>}"
ref="${2:?usage: scripts/update.sh <engine> <ref>}"
cd "$(dirname "$(readlink -f "$0")")/.."

manifest="engines/$engine/engine.json"
[[ -f "$manifest" ]] || { echo "error: no engine '$engine' ($manifest missing)" >&2; exit 64; }
runtime="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$manifest")"

case "$runtime" in
  dart)
    [[ "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: tag must look like v1.2.3" >&2; exit 64; }
    pinned=(pubspec.yaml pubspec.lock)
    current="$(sed -n 's/^      ref: \(v[0-9.]*\)$/\1/p' pubspec.yaml)"
    ;;
  python)
    [[ "$ref" =~ ^[0-9A-Za-z._/-]+$ ]] || { echo "error: invalid ref" >&2; exit 64; }
    pinned=("$manifest")
    current="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["upstream"]["ref"])' "$manifest")"
    ;;
  *) echo "error: unsupported runtime '$runtime'" >&2; exit 64 ;;
esac

if [[ -n "$(git status --porcelain -- "${pinned[@]}")" ]]; then
  echo "error: ${pinned[*]} have uncommitted changes" >&2
  exit 1
fi
[[ "$current" == "$ref" ]] && { echo "$engine already on $ref"; exit 0; }

restore() { git checkout -- "${pinned[@]}"; echo "update aborted; $engine still on $current" >&2; }
trap restore ERR

echo "==> $engine: $current -> $ref"
if [[ "$runtime" == dart ]]; then
  sed -i "s/^      ref: $current\$/      ref: $ref/" pubspec.yaml
  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
    -v "$PWD":/app -w /app dart:stable dart pub get >/dev/null
else
  python3 - "$manifest" "$ref" <<'PY'
import json, sys
path, ref = sys.argv[1], sys.argv[2]
m = json.load(open(path))
m["upstream"]["ref"] = ref
open(path, "w").write(json.dumps(m, indent=2, ensure_ascii=False) + "\n")
PY
fi

echo "==> building candidate image (adapter compile errors stop here)"
docker build -q -t lightnovel-epub-hub:candidate . >/dev/null

echo "==> smoke test"
docker run --rm --read-only --tmpfs /tmp lightnovel-epub-hub:candidate /app/bin/smoke

echo "==> switching service"
if docker image inspect lightnovel-epub-hub:current >/dev/null 2>&1; then
  docker tag lightnovel-epub-hub:current lightnovel-epub-hub:previous
fi
docker tag lightnovel-epub-hub:candidate "lightnovel-epub-hub:$engine-${ref:0:12}"
docker tag lightnovel-epub-hub:candidate lightnovel-epub-hub:current
docker compose up -d --no-build
trap - ERR

git add "${pinned[@]}"
git commit -q -m "chore(deps): bump $engine engine to ${ref:0:12}"
echo "==> done: $engine on $ref (rollback: scripts/rollback.sh). Push with: git push"
