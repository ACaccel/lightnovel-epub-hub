#!/usr/bin/env bash
# Scans the repository for secrets with the pinned gitleaks image; known
# false positives are listed in .gitleaksignore.
#   scripts/gitleaks.sh            # every commit (scripts/check.sh, CI)
#   scripts/gitleaks.sh --staged   # the staged changes (.githooks/pre-commit, scripts/update.sh)
set -euo pipefail

usage="usage: scripts/gitleaks.sh [--staged]"
scan=()
case "${1:-}" in
  "") ;;
  --staged) scan=(--pre-commit --staged) ;;
  *) echo "$usage" >&2; exit 64 ;;
esac
cd "$(dirname "$(readlink -f "$0")")/.."

image=zricethezav/gitleaks:v8.24.2@sha256:b5918eb91b8d2473cec722f066abb4352e4ffdc4ec9f4283ec143aba9ec9ebc4
exec docker run --rm -v "$PWD":/repo:ro "$image" git "${scan[@]}" --no-banner \
  --gitleaks-ignore-path /repo/.gitleaksignore /repo
