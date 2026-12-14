#!/usr/bin/env bash
# Builds a candidate image from the working tree, smoke-tests it (every
# engine's selftest and a live lookup per source), and only then switches the
# running service to it. The replaced image is kept for scripts/rollback.sh.
# Also serves as the first deployment: it creates data/ and runs the service
# as that folder's owner (recorded in .env for Compose).
# The switch restarts the service, so it is refused while a download is
# running unless --force is given. See docs/operations.md.
#   scripts/deploy.sh             # build, smoke test, switch
#   scripts/deploy.sh --offline   # smoke test without contacting the sites
#   scripts/deploy.sh --force     # switch even while a download is running
#   scripts/deploy.sh --check     # only tell whether a switch would interrupt a download
set -euo pipefail

usage="usage: scripts/deploy.sh [--offline] [--force] [--check]"
force=0
check_only=0
smoke_args=()
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    --check) check_only=1 ;;
    --offline) smoke_args+=(--offline) ;;
    *) echo "$usage" >&2; exit 64 ;;
  esac
done
cd "$(dirname "$(readlink -f "$0")")/.."
service_url="${SERVICE_URL:-http://127.0.0.1:8445}"
jobs_url="${JOBS_URL:-$service_url/api/jobs}"
image=lightnovel-epub-hub

# Fails while the running service has a running download: the switch restarts
# it. Queued and paused jobs survive a restart, and a service that does not
# answer has nothing to protect.
check_idle() {
  (( force )) && return 0
  local body running
  body="$(curl -fsS --max-time 5 "$jobs_url" 2>/dev/null)" || return 0
  running="$(python3 -c 'import json,sys; print(sum(j["status"] == "running" for j in json.load(sys.stdin)["jobs"]))' <<<"$body")"
  if [[ "$running" != 0 ]]; then
    echo "error: a download is running; the restart would interrupt it (--force overrides)" >&2
    return 1
  fi
}

check_idle || exit 1
(( check_only )) && exit 0

echo "==> building candidate image"
docker build -q -t "$image:candidate" . >/dev/null

echo "==> smoke test"
docker run --rm --read-only --tmpfs /tmp "$image:candidate" /app/bin/smoke "${smoke_args[@]}"

# The service runs as whoever owns data/, so the files stay the deploying
# user's own. A root-owned data/ is handed over first: Docker creates it that
# way when the service was started before the folder existed. Root itself
# deploys for uid 1000, the image's default user.
mkdir -p data
owner_of() { stat -c '%u:%g' "$1" 2>/dev/null || stat -f '%u:%g' "$1"; }
owner="$(owner_of data)"
if [[ "${owner%%:*}" == 0 ]]; then
  owner="$(id -u):$(id -g)"
  [[ "${owner%%:*}" == 0 ]] && owner=1000:1000
  echo "==> handing data/ to $owner"
  docker run --rm -u 0:0 -v "$PWD/data":/data --entrypoint chown "$image:candidate" -R "$owner" /data
fi
export APP_UID="${owner%%:*}" APP_GID="${owner##*:}"
if ! docker run --rm -u "$owner" -v "$PWD/data":/data --entrypoint sh "$image:candidate" -c 'test -w /data'; then
  echo "error: data/ is not writable by its owner ($owner) inside the container; see docs/operations.md" >&2
  exit 1
fi
# Compose reads .env, so a later plain "docker compose up" keeps the same user.
if [[ "$(grep -E '^APP_[UG]ID=' .env 2>/dev/null | sort | tr '\n' ' ')" != "APP_GID=$APP_GID APP_UID=$APP_UID " ]]; then
  { grep -vE '^APP_[UG]ID=' .env 2>/dev/null || true; echo "APP_UID=$APP_UID"; echo "APP_GID=$APP_GID"; } > .env.tmp
  mv .env.tmp .env
fi

# The build and the smoke test take minutes; a download may have started.
check_idle || exit 1
echo "==> switching service"
if docker image inspect "$image:current" >/dev/null 2>&1; then
  docker tag "$image:current" "$image:previous"
fi
docker tag "$image:candidate" "$image:current"
docker compose up -d --no-build

echo "==> waiting for the service"
for _ in $(seq 60); do
  if curl -fsS --max-time 2 -o /dev/null "$service_url/api/status" 2>/dev/null; then
    echo "==> done: $service_url (rollback: scripts/rollback.sh)"
    exit 0
  fi
  sleep 1
done
echo "error: the service does not answer at $service_url; see: docker compose logs (rollback: scripts/rollback.sh)" >&2
exit 1
