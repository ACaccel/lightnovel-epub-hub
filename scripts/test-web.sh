#!/usr/bin/env bash
# Runs the browser tests of the static web UI in the pinned Playwright image.
# Needs only Docker; nothing is installed on the host.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="mcr.microsoft.com/playwright/python:v1.49.0-jammy"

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
