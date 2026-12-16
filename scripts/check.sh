#!/usr/bin/env bash
# Runs every check of the repository, each in a pinned container; needs only
# Docker. CI runs the same script, so a change that passes here passes there
# (the Windows job aside).
#   scripts/check.sh        # dart format rewrites files in place
#   scripts/check.sh --ci   # dart format only verifies, for CI
set -euo pipefail

usage="usage: scripts/check.sh [--ci]"
format_args=()
for arg in "$@"; do
  case "$arg" in
    --ci) format_args=(--output=none --set-exit-if-changed) ;;
    *) echo "$usage" >&2; exit 64 ;;
  esac
done
cd "$(dirname "$(readlink -f "$0")")/.."

step() { printf '\n== %s\n' "$*"; }

step "Dart: format, analyze, test"
docker build -q -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker >/dev/null
dart_run() {
  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache \
    -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart "$@"
}
dart_run pub get --enforce-lockfile
dart_run format "${format_args[@]}" .
dart_run analyze
dart_run test

step "Web UI: lint (biome.json)"
docker run --rm -v "$PWD":/code:ro ghcr.io/biomejs/biome:2.6.10 lint --error-on-warnings

step "Python: lint (ruff.toml)"
docker run --rm -v "$PWD":/io:ro -w /io ghcr.io/astral-sh/ruff:0.17.7 check --no-cache

step "Shell scripts: lint"
docker run --rm -v "$PWD":/mnt:ro -w /mnt koalaman/shellcheck:v0.11.0 scripts/*.sh engines/bilinovel/engine

step "Workflows: lint"
docker run --rm -v "$PWD":/repo:ro -w /repo rhysd/actionlint:1.7.7

step "Web UI: browser tests"
scripts/test-web.sh

step "Secrets in history"
docker run --rm -v "$PWD":/repo:ro zricethezav/gitleaks:v8.24.2 git /repo \
  --gitleaks-ignore-path /repo/.gitleaksignore

# Offline: lookups on the live sites belong to scripts/deploy.sh, and hosted
# CI runners are likely blocked by the sites' anti-bot checks.
step "Image: build and offline smoke test"
docker build -q -t lightnovel-epub-hub:check . >/dev/null
docker run --rm --read-only --tmpfs /tmp lightnovel-epub-hub:check /app/bin/smoke --offline

printf '\nAll checks passed.\n'
