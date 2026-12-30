# shellcheck shell=bash
# Shared by scripts/deploy.sh and scripts/rollback.sh, which source it after
# changing to the repository root. The image tags are described in
# docs/operations.md.

image=lightnovel-epub-hub
service_url="${SERVICE_URL:-http://127.0.0.1:8445}"

# Prints the image ID behind a tag of $image, or nothing when the tag is
# missing.
image_id() { docker image inspect -f '{{.Id}}' "$image:$1" 2>/dev/null || true; }

# Fails while the running service has a running download: a restart
# interrupts it. Queued and paused jobs survive a restart, and a refused
# connection (curl exit 7) means no service, so nothing to protect. Any other
# failure to read the job list fails too, since it could hide a running
# download.
check_idle() {
  local url="$service_url/api/jobs" body running rc=0
  body="$(curl -fsS --max-time 5 "$url" 2>/dev/null)" || rc=$?
  (( rc == 7 )) && return 0
  if (( rc != 0 )); then
    echo "error: cannot read $url (curl exit $rc), so a running download cannot be ruled out (--force overrides)" >&2
    return 1
  fi
  if ! running="$(python3 -c 'import json,sys; print(sum(j["status"] == "running" for j in json.load(sys.stdin)["jobs"]))' <<<"$body" 2>/dev/null)"; then
    echo "error: $url did not answer with the expected job list (--force overrides)" >&2
    return 1
  fi
  if [[ "$running" != 0 ]]; then
    echo "error: a download is running; the restart would interrupt it (--force overrides)" >&2
    return 1
  fi
}

# Waits up to a minute for /api/status to answer, asking at least once.
# SERVICE_WAIT_SECONDS shortens the wait for test/scripts/.
wait_for_service() {
  local deadline=$((SECONDS + ${SERVICE_WAIT_SECONDS:-60}))
  until curl -fsS --max-time 2 -o /dev/null "$service_url/api/status" 2>/dev/null; do
    (( SECONDS < deadline )) || return 1
    sleep 1
  done
}

# Points :current back at :previous, restarts the service on it and waits for
# it to answer.
start_previous() {
  docker tag "$image:previous" "$image:current"
  docker compose up -d --no-build && wait_for_service
}
