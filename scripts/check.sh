#!/usr/bin/env bash
# Runs every check of the repository; the tools run in containers pinned by
# digest, so it needs Docker, plus python3 for the notices check. CI runs the
# same script, so a change that passes here passes there; the Windows checks
# run only in CI (scripts/check-windows.ps1).
#   scripts/check.sh        # dart format rewrites files in place
#   scripts/check.sh --ci   # dart format only verifies, for CI
set -euo pipefail

usage="usage: scripts/check.sh [--ci]"
ci=0
format_args=()
for arg in "$@"; do
  case "$arg" in
    --ci) ci=1; format_args=(--output=none --set-exit-if-changed) ;;
    *) echo "$usage" >&2; exit 64 ;;
  esac
done
cd "$(dirname "$(readlink -f "$0")")/.."

step() { printf '\n== %s\n' "$*"; }
fail() { echo "error: $*" >&2; exit 1; }

step "Pins: one Dart version everywhere"
base_of() { sed -n 's/^FROM \(dart:[^ ]*\).*/\1/p' "$1" | head -1; }
[[ -n "$(base_of Dockerfile)" && "$(base_of Dockerfile)" == "$(base_of docker/dev.Dockerfile)" ]] \
  || fail "Dockerfile and docker/dev.Dockerfile use different Dart images"
image_dart="$(scripts/dart.sh --version | sed -n 's/^Dart SDK version: \([0-9.]*\) .*/\1/p')"
ci_dart="$(sed -n 's/^ *sdk: *\([0-9.]*\) *$/\1/p' .github/workflows/ci.yml)"
[[ -n "$image_dart" && "$image_dart" == "$ci_dart" ]] \
  || fail "the Dart image has Dart $image_dart, the windows job in ci.yml sets sdk: $ci_dart"
echo "Dart $image_dart"

# Each human doc has a Simplified Chinese translation with the same
# structure (AGENTS.md, Rules).
step "Docs: every translation in docs/zh-CN has the same headings"
heading_counts() {
  awk '/^(```|~~~)/ { fence = !fence; next }
       !fence && /^#+ / { match($0, /^#+/); n[RLENGTH]++ }
       END { for (i = 1; i <= 6; i++) printf "h%d=%d ", i, n[i] + 0 }' "$1"
}
pairs=(README.md:docs/zh-CN/README.md)
for f in docs/*.md; do pairs+=("$f:docs/zh-CN/${f#docs/}"); done
if [[ -e CHANGELOG.md || -e docs/zh-CN/CHANGELOG.md ]]; then
  pairs+=(CHANGELOG.md:docs/zh-CN/CHANGELOG.md)
fi
for f in docs/zh-CN/*.md; do
  case "${f#docs/zh-CN/}" in
    README.md | CHANGELOG.md) ;;
    *) [[ -e "docs/${f#docs/zh-CN/}" ]] || fail "$f translates nothing: docs/${f#docs/zh-CN/} is missing" ;;
  esac
done
for pair in "${pairs[@]}"; do
  source_doc="${pair%%:*}" translation="${pair#*:}"
  [[ -e "$source_doc" ]] || fail "$translation has no source $source_doc"
  [[ -e "$translation" ]] || fail "$source_doc has no translation $translation"
  [[ "$(heading_counts "$source_doc")" == "$(heading_counts "$translation")" ]] \
    || fail "$source_doc ($(heading_counts "$source_doc")) and $translation ($(heading_counts "$translation")) differ in headings"
done
echo "${#pairs[@]} documents"

step "Dart: format, analyze, test"
scripts/dart.sh pub get --enforce-lockfile
scripts/dart.sh format "${format_args[@]}" .
scripts/dart.sh analyze
# Tests must not hit the network; the container has none.
scripts/dart.sh --no-network test

step "Third-party notices match pubspec.lock"
scripts/third-party-notices.sh --check

step "Web UI: lint (biome.json)"
docker run --rm -v "$PWD":/code:ro \
  ghcr.io/biomejs/biome:2.6.10@sha256:c80979f52821ead44985db66b9d5ccdabf6336e6cff29193aad1d72f63fb1872 \
  lint --error-on-warnings

step "Python: lint (ruff.toml)"
docker run --rm -v "$PWD":/io:ro -w /io \
  ghcr.io/astral-sh/ruff:0.17.7@sha256:4f73d03f5f22c169f1f2231c6e57f2122e2cd3d7079d2dcd373dd56ee8601e99 \
  check --no-cache

step "Shell scripts: lint"
docker run --rm -v "$PWD":/mnt:ro -w /mnt \
  koalaman/shellcheck:v0.11.0@sha256:61862eba1fcf09a484ebcc6feea46f1782532571a34ed51fedf90dd25f925a8d \
  -x scripts/*.sh scripts/lib/*.sh test/scripts/*.sh engines/bilinovel/engine .githooks/pre-commit

step "Scripts: deploy, rollback and update tests"
test/scripts/deploy_test.sh

step "Workflows: lint"
docker run --rm -v "$PWD":/repo:ro -w /repo \
  rhysd/actionlint:1.7.7@sha256:887a259a5a534f3c4f36cb02dca341673c6089431057242cdc931e9f133147e9

step "Web UI: browser tests"
scripts/test-web.sh

step "Secrets in history"
scripts/gitleaks.sh

# Offline and without a network: lookups on the live sites belong to
# scripts/deploy.sh, and hosted CI runners are likely blocked by the sites'
# anti-bot checks.
step "Image: build and offline smoke test"
docker build -q -t lightnovel-epub-hub:check . >/dev/null
docker run --rm --network none --read-only --tmpfs /tmp lightnovel-epub-hub:check /app/bin/smoke --offline

printf '\nAll checks passed.\n'
if (( ! ci )) && [[ "$(git config --get core.hooksPath || true)" != .githooks ]]; then
  echo "hint: to scan staged changes for secrets before each commit, run: git config core.hooksPath .githooks"
fi
