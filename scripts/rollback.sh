#!/usr/bin/env bash
# Switches the service back to the image that ran before the last switch
# (:previous) and waits for it to answer; the replaced image is kept as
# :rolled-back. The restart is refused while a download is running unless
# --force is given. The pin commit of scripts/update.sh stays in place;
# revert it with `git revert` if that upstream version should not be retried.
# See docs/operations.md.
#   scripts/rollback.sh
#   scripts/rollback.sh --force   # even while a download is running
set -euo pipefail

usage="usage: scripts/rollback.sh [--force]"
force=0
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    *) echo "$usage" >&2; exit 64 ;;
  esac
done
cd "$(dirname "$(readlink -f "$0")")/.."
# shellcheck source=scripts/lib/service.sh
. scripts/lib/service.sh

previous="$(image_id previous)"
current="$(image_id current)"
if [[ -z "$previous" ]]; then
  echo "error: no previous image to roll back to" >&2
  exit 1
fi
if [[ "$previous" == "$current" ]]; then
  echo "error: $image:previous is the image the service already uses; there is no older one" >&2
  exit 1
fi
(( force )) || check_idle || exit 1

replaced="$(image_id rolled-back)"
if [[ -n "$current" ]]; then
  if [[ -n "$replaced" && "$replaced" != "$current" ]]; then
    echo "note: $image:rolled-back moves to the image being replaced; the one it named stays available as ${replaced#sha256:} until pruned" >&2
  fi
  docker tag "$image:current" "$image:rolled-back"
fi
echo "==> switching back to $image:previous"
if ! start_previous; then
  echo "error: $image:previous does not answer at $service_url; see: docker compose logs" >&2
  # Running this script again would refuse: :current is :previous by now.
  if [[ -n "$current" ]]; then
    echo "to return to the replaced image: docker tag $image:rolled-back $image:current && docker compose up -d --no-build" >&2
  fi
  exit 1
fi
echo "==> rolled back; the replaced image is tagged $image:rolled-back"
