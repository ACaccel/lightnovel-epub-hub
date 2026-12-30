#!/usr/bin/env bash
# Builds a candidate image from the working tree, smoke-tests it (every
# engine's selftest and a live lookup per source), and only then switches the
# running service to it. The replaced image is kept for scripts/rollback.sh.
# When the switched service does not answer within a minute, the script
# switches back to that image by itself.
# Also serves as the first deployment: it creates data/ and runs the service
# as that folder's owner (recorded in .env for Compose).
# The switch restarts the service, so it is refused while a download is
# running unless --force is given. See docs/operations.md.
#   scripts/deploy.sh             # build, smoke test, switch
#   scripts/deploy.sh --offline   # smoke test without contacting the sites
#   scripts/deploy.sh --force     # switch even while a download is running
#   scripts/deploy.sh --check     # only tell whether a switch would interrupt a download
# Exit status:
#   0  the service runs the new image
#   1  stopped before the switch; the service was not touched
#   3  the new image did not answer; the service runs :previous again
#   4  the new image did not answer, and :previous does not either
#   5  the new image did not answer and there is no :previous; it stays running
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
# shellcheck source=scripts/lib/service.sh
. scripts/lib/service.sh

if (( check_only )); then
  (( force )) && echo "note: --force is ignored with --check" >&2
  check_idle
  exit
fi
(( force )) || check_idle || exit 1

echo "==> building candidate image"
docker build -q -t "$image:candidate" . >/dev/null

echo "==> smoke test"
docker run --rm --read-only --tmpfs /tmp "$image:candidate" /app/bin/smoke "${smoke_args[@]}"

# The service runs as whoever owns data/, so the files stay the deploying
# user's own. A root-owned data/ is handed over first: Docker creates it that
# way when the service was started before the folder existed. Root itself
# deploys for uid 1000, the image's default user.
mkdir -p data
owner="$(stat -c '%u:%g' data)"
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
(( force )) || check_idle || exit 1
echo "==> switching service"
# :previous must stay an image that answered. :failed marks one that has not:
# it goes on the candidate before the switch and comes off once the service
# answers, so an interrupted wait (Ctrl-C, lost SSH session, reboot) leaves it
# in place. The running image is kept unless it carries the mark or is the
# candidate itself (nothing changed, so nothing to mark either).
candidate="$(image_id candidate)"
current="$(image_id current)"
if [[ -n "$current" && "$current" != "$candidate" ]]; then
  if [[ "$current" != "$(image_id failed)" ]]; then
    docker tag "$image:current" "$image:previous"
  else
    # The mark is about to move. Untagging first means no interruption can
    # leave the unanswered image as :current without it. One between this
    # and the tagging below leaves no :current; the container keeps running,
    # and running this script again tags it as on a first deployment.
    docker image rm "$image:current" >/dev/null
  fi
fi
if [[ "$current" != "$candidate" ]]; then
  docker tag "$image:candidate" "$image:failed"
fi
docker tag "$image:candidate" "$image:current"
echo "==> waiting for the service"
if docker compose up -d --no-build && wait_for_service; then
  if [[ "$(image_id failed)" == "$candidate" ]]; then
    docker image rm "$image:failed" >/dev/null \
      || echo "warning: could not remove $image:failed; the next deployment will not keep this image as :previous" >&2
  fi
  echo "==> done: $service_url (rollback: scripts/rollback.sh)"
  exit 0
fi

docker tag "$image:candidate" "$image:failed"
echo "error: the new image does not answer at $service_url; it is tagged $image:failed (see: docker compose logs)" >&2
previous="$(image_id previous)"
if [[ -z "$previous" || "$previous" == "$candidate" ]]; then
  echo "error: there is no previous image to switch back to; the service stays on the new image" >&2
  exit 5
fi
echo "==> switching back to $image:previous" >&2
if start_previous; then
  echo "error: deployment failed; the service runs $image:previous again" >&2
  exit 3
fi
echo "error: $image:previous does not answer either; see: docker compose logs" >&2
exit 4
