#!/usr/bin/env bash
# Runs the browser tests of the static web UI in the pinned Playwright image.
# Needs only Docker; nothing is installed on the host.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The tag's version must equal playwright== in test/browser/requirements.txt:
# the pip package drives the browsers the image ships.
image="mcr.microsoft.com/playwright/python:v1.49.0-jammy@sha256:70c06141ac9041eedef4a68387ea978ceb090c37bd5b66583353b7fe17b9f3d7"

tag_version="$(sed -n 's/^[^:]*:v\([0-9.]*\)-.*/\1/p' <<<"$image")"
pip_version="$(sed -n 's/^playwright==\([0-9.]*\)$/\1/p' "$root/test/browser/requirements.txt")"
if [[ -z "$tag_version" || "$tag_version" != "$pip_version" ]]; then
  echo "error: Playwright image $tag_version and test/browser/requirements.txt playwright==$pip_version differ" >&2
  exit 1
fi

exec docker run --rm --ipc=host \
  -v "$root/web:/web:ro" \
  -v "$root/test/browser:/tests:ro" \
  -w /tests \
  -e PYTHONDONTWRITEBYTECODE=1 \
  "$image" bash -c '
    set -e
    pip install -q --disable-pip-version-check --root-user-action=ignore -r requirements.txt
    python3 -m http.server 8765 -d /web >/dev/null 2>&1 &
    srv=$!
    trap "kill $srv" EXIT
    python3 -m pytest -p no:cacheprovider -q
  '
