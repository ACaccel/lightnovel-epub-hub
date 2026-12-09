#!/usr/bin/env bash
# Pins an engine's upstream to a new ref, builds and smoke-tests a candidate
# image (every engine's selftest and a live lookup), and only then swaps it
# in and commits the pin. A Dart engine bump also has to pass dart analyze and
# dart test first. The swap restarts the service, so it is refused while
# downloads are queued, running or paused unless --force is given.
# See docs/engines.md.
#   scripts/update.sh bilinovel v0.2.53     # Dart engine: tag in pubspec.yaml
#   scripts/update.sh wenku8 <commit>       # Python engine: 40-hex commit in engine.json
#   scripts/update.sh --force <engine> <ref>
set -euo pipefail

usage="usage: scripts/update.sh [--force] <engine> <ref>"
force=0
if [[ "${1:-}" == --force ]]; then force=1; shift; fi
engine="${1:?$usage}"
ref="${2:?$usage}"
cd "$(dirname "$(readlink -f "$0")")/.."
jobs_url="${JOBS_URL:-http://127.0.0.1:8445/api/jobs}"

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

# Fails while the running service has queued, running or paused downloads: the
# swap restarts it. A service that does not answer has nothing to protect.
check_idle() {
  (( force )) && return 0
  local body running
  # Queued and paused jobs survive a restart; only a running one is cut off.
  body="$(curl -fsS --max-time 5 "$jobs_url" 2>/dev/null)" || return 0
  running="$(python3 -c 'import json,sys; print(sum(j["status"] == "running" for j in json.load(sys.stdin)["jobs"]))' <<<"$body")"
  if [[ "$running" != 0 ]]; then
    echo "error: a download is running; the restart would interrupt it (--force overrides)" >&2
    return 1
  fi
}

check_idle || exit 1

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

echo "==> building candidate image (adapter compile errors stop here)"
docker build -q -t lightnovel-epub-hub:candidate . >/dev/null

echo "==> smoke test"
docker run --rm --read-only --tmpfs /tmp lightnovel-epub-hub:candidate /app/bin/smoke

check_idle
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
