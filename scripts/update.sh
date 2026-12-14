#!/usr/bin/env bash
# Pins an engine's upstream to a new ref, deploys it with scripts/deploy.sh
# (candidate image, smoke test with a live lookup, then the swap), and commits
# the pin once the service runs on it. A Dart engine bump also has to pass
# dart analyze and dart test first. The swap restarts the service, so it is
# refused while a download is running unless --force is given.
# See docs/engines.md.
#   scripts/update.sh bilinovel v0.2.53     # Dart engine: tag in pubspec.yaml
#   scripts/update.sh wenku8 <commit>       # Python engine: 40-hex commit in engine.json
#   scripts/update.sh --force <engine> <ref>
set -euo pipefail

usage="usage: scripts/update.sh [--force] <engine> <ref>"
deploy=(scripts/deploy.sh)
if [[ "${1:-}" == --force ]]; then deploy+=(--force); shift; fi
engine="${1:?$usage}"
ref="${2:?$usage}"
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
    [[ "$ref" =~ ^[0-9a-f]{40}$ ]] || { echo "error: ref must be a full 40-hex commit" >&2; exit 64; }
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

# The dev image runs the Dart steps below; it must build on the same Dart base
# as the production image.
base_of() { sed -n 's/^FROM \(dart:[^ ]*\).*/\1/p' "$1" | head -1; }
[[ -n "$(base_of Dockerfile)" && "$(base_of Dockerfile)" == "$(base_of docker/dev.Dockerfile)" ]] \
  || { echo "error: Dockerfile and docker/dev.Dockerfile use different Dart bases" >&2; exit 1; }

# Asked before the pin changes, so a refusal leaves nothing to undo; the
# deployment asks again right before the swap.
"${deploy[@]}" --check

restore() { git checkout -- "${pinned[@]}"; echo "update aborted; $engine still on $current" >&2; }
trap restore ERR

echo "==> $engine: $current -> $ref"
if [[ "$runtime" == dart ]]; then
  sed -i "s/^      ref: $current\$/      ref: $ref/" pubspec.yaml
  docker build -q -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker >/dev/null
  dart_run() {
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
      -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart "$@"
  }
  dart_run pub get >/dev/null
  echo "==> analyze and test"
  dart_run analyze
  dart_run test
else
  python3 - "$manifest" "$ref" <<'PY'
import json, sys
path, ref = sys.argv[1], sys.argv[2]
m = json.load(open(path))
m["upstream"]["ref"] = ref
open(path, "w").write(json.dumps(m, indent=2, ensure_ascii=False) + "\n")
PY
fi

# Adapter compile errors stop the candidate build; nothing is switched then.
"${deploy[@]}"
docker tag lightnovel-epub-hub:current "lightnovel-epub-hub:$engine-${ref:0:12}"
trap - ERR

git add "${pinned[@]}"
git commit -q -m "chore(deps): bump $engine engine to ${ref:0:12}"
echo "==> done: $engine on $ref (rollback: scripts/rollback.sh). Push with: git push"
