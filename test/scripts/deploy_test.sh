#!/usr/bin/env bash
# Tests scripts/deploy.sh, rollback.sh and update.sh in a temporary copy, with
# stubs for docker and curl, so no real image, service or repository is
# touched. Needs bash, git and python3.
#   test/scripts/deploy_test.sh             # every case
#   test/scripts/deploy_test.sh interrupt   # cases whose name contains the word
# SCRIPTS_DIR names another copy of scripts/ to test.
set -euo pipefail

root="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"
scripts_dir="$(readlink -f "${SCRIPTS_DIR:-$root/scripts}")"
filter="${1:-}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Inherited GIT_DIR and the like (set inside hooks) would point the sandbox's
# git commands at the real repository.
for var in "${!GIT_@}"; do unset "$var"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

real_git="$(command -v git)"
stubs="$tmp/bin"
mkdir "$stubs"

# Tags are files in $STATE/tags holding an image ID; $STATE/good lists the
# images that answer.
cat >"$stubs/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
tags="$STATE/tags"
case "$1" in
  image)
    case "$2" in
      inspect) cat "$tags/${*: -1:1}" 2>/dev/null | grep . ;;
      rm) rm "$tags/$3" ;;
      *) exit 99 ;;
    esac
    ;;
  build)
    [[ ! -e "$STATE/build-fails" ]] || exit 1
    cp "$STATE/next" "$tags/lightnovel-epub-hub:candidate"
    ;;
  run)
    if [[ "$*" == */app/bin/smoke* && -e "$STATE/smoke-fails" ]]; then exit 1; fi
    ;;
  tag)
    # Simulates the script dying right before :current moves to the candidate.
    if [[ -e "$STATE/die-before-switch" && "$2" == *:candidate && "$3" == *:current ]]; then
      kill -KILL "$PPID"
      exit 1
    fi
    cp "$tags/$2" "$tags/$3"
    ;;
  compose) cp "$tags/lightnovel-epub-hub:current" "$STATE/running" ;;
  *) exit 99 ;;
esac
STUB

cat >"$stubs/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${*: -1}" in
  */api/jobs)
    if [[ -e "$STATE/downloading" ]]; then
      echo '{"jobs":[{"status":"running"}]}'
    else
      echo '{"jobs":[]}'
    fi
    ;;
  */api/status)
    # Simulates an interrupted wait: the script dies while asking.
    if [[ -e "$STATE/die-waiting" ]]; then
      kill -KILL "$PPID"
      exit 1
    fi
    grep -qxF "$(cat "$STATE/running")" "$STATE/good" || exit 22
    ;;
  *) exit 99 ;;
esac
STUB

# The only real tool that could reach outside: refuse to leave the sandbox.
cat >"$stubs/git" <<STUB
#!/usr/bin/env bash
[[ "\$(pwd -P)/" == "$(cd "$tmp" && pwd -P)/"* ]] || { echo "git outside the sandbox" >&2; exit 99; }
exec "$real_git" "\$@"
STUB
chmod +x "$stubs"/*

export PATH="$stubs:$PATH"
export SERVICE_URL=http://stub.invalid SERVICE_WAIT_SECONDS=0
export DOCKER_HOST=unix:///nonexistent

image=lightnovel-epub-hub
old_ref=1111111111111111111111111111111111111111
new_ref=2222222222222222222222222222222222222222
failures=0
count=0

# A fresh copy of the scripts, its state and a repository around it.
sandbox() {
  count=$((count + 1))
  box="$tmp/case$count"
  export STATE="$box/state"
  repo="$box/repo"
  mkdir -p "$STATE/tags" "$repo/scripts/lib" "$repo/engines/demo" "$repo/docker"
  cp "$scripts_dir"/{deploy,rollback,update}.sh "$repo/scripts/"
  cp "$scripts_dir/lib/service.sh" "$repo/scripts/lib/"
  printf '#!/usr/bin/env bash\n' >"$repo/scripts/gitleaks.sh"
  chmod +x "$repo"/scripts/*.sh
  echo 'FROM dart:stub' >"$repo/Dockerfile"
  echo 'FROM dart:stub' >"$repo/docker/dev.Dockerfile"
  printf '{"runtime": "python", "upstream": {"ref": "%s"}}\n' "$old_ref" >"$repo/engines/demo/engine.json"
  printf 'data/\n.env\n' >"$repo/.gitignore"
  echo original >"$repo/notes.txt"
  : >"$STATE/good"
  (cd "$repo" && git init -q && git add . && git commit -q -m init)
}

tag() { echo "$2" >"$STATE/tags/$image:$1"; }
tagged() { cat "$STATE/tags/$image:$1" 2>/dev/null || echo -; }
good() { printf '%s\n' "$@" >>"$STATE/good"; }
# The service runs $1, which is what :current names.
serving() { tag current "$1"; echo "$1" >"$STATE/running"; }

# Runs a script of the sandbox, leaving its exit status in $status.
run() {
  local script="$1"
  shift
  status=0
  # The group keeps bash's "Killed" notice out of the output.
  { (cd "$repo" && "scripts/$script" "$@") >"$box/out" 2>&1; } 2>/dev/null || status=$?
}
deploy() { echo "$1" >"$STATE/next"; shift; run deploy.sh "$@"; }

# Collects mismatches of the current case in $problems.
expect() { [[ "$2" == "$3" ]] || problems+="    $1: expected '$3', got '$2'"$'\n'; }
expect_tags() {
  local pair
  for pair in "$@"; do expect ":${pair%%=*}" "$(tagged "${pair%%=*}")" "${pair#*=}"; done
}
expect_output() { grep -qF -- "$1" "$box/out" || problems+="    output lacks: $1"$'\n'; }

test_case() {
  local name="$1" body="$2"
  [[ "$name" == *"$filter"* ]] || return 0
  sandbox
  problems=""
  "$body"
  if [[ -z "$problems" ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    printf '%s' "$problems"
    sed 's/^/    | /' "$box/out" 2>/dev/null || true
    failures=$((failures + 1))
  fi
}

# ---- deploy.sh

deploy_ok() {
  serving v1; good v1 v2
  deploy v2
  expect status "$status" 0
  expect_tags current=v2 previous=v1 failed=-
}
deploy_first() {
  good v1
  deploy v1
  expect status "$status" 0
  expect_tags current=v1 previous=- failed=-
}
deploy_identical() {
  serving v2; tag previous v1; good v1 v2
  deploy v2
  expect status "$status" 0
  expect_tags current=v2 previous=v1 failed=-
}
deploy_build_fails() {
  serving v1; touch "$STATE/build-fails"
  deploy v2
  expect status "$status" 1
  expect_tags current=v1 previous=- failed=-
}
deploy_smoke_fails() {
  serving v1; touch "$STATE/smoke-fails"
  deploy v2
  expect status "$status" 1
  expect_tags current=v1 previous=- failed=-
}
deploy_busy() {
  serving v1; touch "$STATE/downloading"; good v2
  deploy v2
  expect status "$status" 1
  expect_tags current=v1 candidate=-
  deploy v2 --force
  expect "status with --force" "$status" 0
  expect_tags current=v2 previous=v1
}
deploy_check() {
  serving v1
  deploy v2 --check
  expect "status when idle" "$status" 0
  touch "$STATE/downloading"
  deploy v2 --check --force
  expect "status while downloading" "$status" 1
  expect_tags current=v1 candidate=-
}
deploy_switches_back() {
  serving v1; good v1
  deploy v2
  expect status "$status" 3
  expect_tags current=v1 previous=v1 failed=v2
}
deploy_neither_answers() {
  serving v1
  deploy v2
  expect status "$status" 4
  expect_tags current=v1 previous=v1 failed=v2
}
deploy_no_previous() {
  deploy v1
  expect status "$status" 5
  expect_tags current=v1 previous=- failed=v1
  good v2
  deploy v2
  expect "next status" "$status" 0
  expect_tags current=v2 previous=- failed=-
}
deploy_identical_stops_answering() {
  serving v2; tag previous v1; good v1
  deploy v2
  expect status "$status" 3
  expect_tags current=v1 previous=v1 failed=v2
}
deploy_retry_clears_mark() {
  serving v1; good v1
  deploy v2
  good v2 v3
  deploy v2
  expect "retry status" "$status" 0
  expect_tags failed=-
  deploy v3
  expect_tags current=v3 previous=v2
}
deploy_interrupted_wait() {
  serving v1; good v1 v3
  touch "$STATE/die-waiting"
  deploy v2
  expect "killed status" "$status" 137
  rm "$STATE/die-waiting"
  deploy v3
  expect status "$status" 0
  expect_tags current=v3 previous=v1 failed=-
}
deploy_interrupted_twice() {
  serving v1; good v1 v4
  touch "$STATE/die-waiting"
  deploy v2
  rm "$STATE/die-waiting"
  # The second run dies while the mark has moved on but :current has not.
  touch "$STATE/die-before-switch"
  deploy v3
  expect "killed status" "$status" 137
  rm "$STATE/die-before-switch"
  deploy v4
  expect status "$status" 0
  expect_tags current=v4 previous=v1 failed=-
}
deploy_interrupted_identical() {
  serving v2; tag previous v1; good v1 v2 v3
  touch "$STATE/die-waiting"
  deploy v2
  rm "$STATE/die-waiting"
  deploy v3
  expect status "$status" 0
  expect_tags current=v3 previous=v2
}

# ---- rollback.sh

rollback_ok() {
  serving v2; tag previous v1; good v1
  run rollback.sh
  expect status "$status" 0
  expect_tags current=v1 previous=v1 rolled-back=v2
}
rollback_no_previous() {
  serving v1
  run rollback.sh
  expect status "$status" 1
  expect_output "no previous image"
  expect_tags current=v1 rolled-back=-
}
rollback_same_image() {
  serving v1; tag previous v1
  run rollback.sh
  expect status "$status" 1
  expect_output "there is no older one"
  expect_tags current=v1 rolled-back=-
}
rollback_busy() {
  serving v2; tag previous v1; good v1; touch "$STATE/downloading"
  run rollback.sh
  expect status "$status" 1
  expect_tags current=v2 rolled-back=-
  run rollback.sh --force
  expect "status with --force" "$status" 0
  expect_tags current=v1 rolled-back=v2
}
rollback_no_answer() {
  serving v2; tag previous v1
  run rollback.sh
  expect status "$status" 1
  expect_output "docker tag $image:rolled-back $image:current && docker compose up -d --no-build"
  expect_tags current=v1 rolled-back=v2
}

# ---- update.sh

pin() { sed -n 's/.*"ref": "\([0-9a-f]*\)".*/\1/p' "$repo/engines/demo/engine.json"; }
in_repo() { (cd "$repo" && git "$@"); }
# Stages an unrelated change, which every outcome has to leave alone.
stage_notes() { echo edited >"$repo/notes.txt"; in_repo add notes.txt; }
update() { echo "$1" >"$STATE/next"; run update.sh demo "$new_ref"; }
# expect_repo <pin> <commits> <git status>
expect_repo() {
  expect pin "$(pin)" "$1"
  expect commits "$(in_repo rev-list --count HEAD)" "$2"
  expect "git status" "$(in_repo status --porcelain)" "$3"
}

update_ok() {
  serving v1; good v1 v2; stage_notes
  update v2
  expect status "$status" 0
  expect_repo "$new_ref" 2 "M  notes.txt"
  expect "committed files" "$(in_repo show --name-only --format= HEAD)" engines/demo/engine.json
  expect_tags "demo-${new_ref:0:12}=v2"
}
update_fails_before_switch() {
  serving v1; good v1; stage_notes; touch "$STATE/smoke-fails"
  update v2
  expect status "$status" 1
  expect_repo "$old_ref" 1 "M  notes.txt"
  expect_tags current=v1
}
update_switched_back() {
  serving v1; good v1; stage_notes
  update v2
  expect status "$status" 1
  expect_output "back on the previous image"
  expect_repo "$old_ref" 1 "M  notes.txt"
}
update_neither_answers() {
  serving v1; stage_notes
  update v2
  expect status "$status" 1
  expect_output "does not answer either"
  expect_repo "$old_ref" 1 "M  notes.txt"
}
update_no_previous() {
  update v2
  expect status "$status" 1
  expect_output "left uncommitted"
  expect_repo "$new_ref" 1 " M engines/demo/engine.json"
}

test_case "deploy: the new image answers (0)" deploy_ok
test_case "deploy: first deployment" deploy_first
test_case "deploy: identical image keeps :previous" deploy_identical
test_case "deploy: build failure stops before the switch (1)" deploy_build_fails
test_case "deploy: smoke failure stops before the switch (1)" deploy_smoke_fails
test_case "deploy: running download refused without --force (1)" deploy_busy
test_case "deploy: --check" deploy_check
test_case "deploy: switches back (3)" deploy_switches_back
test_case "deploy: neither image answers (4)" deploy_neither_answers
test_case "deploy: no previous image (5)" deploy_no_previous
test_case "deploy: identical image stops answering (3)" deploy_identical_stops_answering
test_case "deploy: a failed image that later answers is kept" deploy_retry_clears_mark
test_case "deploy: interrupt during the wait" deploy_interrupted_wait
test_case "deploy: interrupt again before the switch" deploy_interrupted_twice
test_case "deploy: interrupt while redeploying the identical image" deploy_interrupted_identical
test_case "rollback: success" rollback_ok
test_case "rollback: no :previous" rollback_no_previous
test_case "rollback: :previous already running" rollback_same_image
test_case "rollback: running download refused without --force" rollback_busy
test_case "rollback: :previous does not answer" rollback_no_answer
test_case "update: commits only the pins" update_ok
test_case "update: restores the pins on a failure before the switch" update_fails_before_switch
test_case "update: restores the pins after exit 3" update_switched_back
test_case "update: restores the pins after exit 4" update_neither_answers
test_case "update: keeps the pins uncommitted after exit 5" update_no_previous

if (( count == 0 )); then
  echo "error: no case matches '$filter'" >&2
  exit 1
fi
if (( failures )); then
  echo "$failures of $count cases failed" >&2
  exit 1
fi
echo "$count cases passed"
