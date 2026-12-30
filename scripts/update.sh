#!/usr/bin/env bash
# Pins an engine's upstream to a new ref, deploys it with scripts/deploy.sh
# (candidate image, smoke test with a live lookup, then the swap), and commits
# the pin once the service runs on it. A Dart engine bump also has to pass
# dart analyze and dart test first, and regenerates THIRD_PARTY_NOTICES. The
# swap restarts the service, so it is refused while a download is running
# unless --force is given. Until the swap, any failure restores the pins.
# See docs/operations.md (升級引擎).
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
image=lightnovel-epub-hub

manifest="engines/$engine/engine.json"
[[ -f "$manifest" ]] || { echo "error: no engine '$engine' ($manifest missing)" >&2; exit 64; }
runtime="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$manifest")"

case "$runtime" in
  dart)
    [[ "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: tag must look like v1.2.3" >&2; exit 64; }
    # The notices name the upstream commit, and the image ships them.
    pinned=(pubspec.yaml pubspec.lock THIRD_PARTY_NOTICES)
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

# Until the service runs the new pin, every exit except success puts the
# pinned files back, so the repository keeps describing the running service.
restore=1
on_exit() {
  local status=$?
  if (( status != 0 && restore )); then
    git checkout -- "${pinned[@]}"
    echo "update aborted; pins restored, $engine still on $current" >&2
  fi
}
trap on_exit EXIT

echo "==> $engine: $current -> $ref"
if [[ "$runtime" == dart ]]; then
  sed -i "s/^      ref: $current\$/      ref: $ref/" pubspec.yaml
  scripts/dart.sh pub get >/dev/null
  echo "==> analyze and test"
  scripts/dart.sh analyze
  scripts/dart.sh --no-network test
  scripts/third-party-notices.sh
else
  # Only the pinned value is replaced, so the file keeps its layout.
  python3 - "$manifest" "$current" "$ref" <<'PY'
import json, sys
path, current, ref = sys.argv[1:]
text = open(path, encoding="utf-8").read()
old = f'"ref": "{current}"'
if text.count(old) != 1:
    sys.exit(f"{path}: expected exactly one {old}")
text = text.replace(old, f'"ref": "{ref}"')
if json.loads(text)["upstream"]["ref"] != ref:
    sys.exit(f"{path}: upstream.ref was not the value replaced")
open(path, "w", encoding="utf-8").write(text)
PY
fi

# Adapter compile errors stop the candidate build; nothing is switched then.
status=0
"${deploy[@]}" || status=$?
case "$status" in
  0) ;;
  3)
    echo "error: $engine $ref was deployed but did not answer; the service is back on the previous image" >&2
    exit 1
    ;;
  4)
    echo "error: $engine $ref was deployed but did not answer, and the previous image does not answer either; see: docker compose logs" >&2
    exit 1
    ;;
  5)
    restore=0
    echo "error: $engine $ref was deployed but does not answer, and there is no previous image; the service stays on it and the pins are left uncommitted (see: docker compose logs)" >&2
    exit 1
    ;;
  *) exit "$status" ;;
esac
restore=0
docker tag "$image:current" "$image:$engine-${ref:0:12}"

git add "${pinned[@]}"
if ! scripts/gitleaks.sh --staged; then
  echo "error: the secret scan rejected the staged pins; the service runs $engine $ref, but nothing is committed" >&2
  exit 1
fi
# Only the pins: whatever else was staged stays staged.
git commit -q -m "chore(deps): bump $engine engine to ${ref:0:12}" -- "${pinned[@]}"
echo "==> done: $engine on $ref (rollback: scripts/rollback.sh). Push with: git push"
