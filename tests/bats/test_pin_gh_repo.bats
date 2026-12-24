#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0
load test_helper_bash5

SESSION_ID="11111111-2222-3333-4444-555555555555"

setup() {
  resolve_bash5
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  HOOK_SOURCE="$REPO_ROOT/private_dot_claude/hooks/executable_pin-gh-repo.sh"
  HOME="$BATS_TEST_TMPDIR/home"
  RECORD="$HOME/.local/state/gh-here/sessions/$SESSION_ID"
  CLAUDE_ENV_FILE="$BATS_TEST_TMPDIR/env.sh"
  PROJECT="$BATS_TEST_TMPDIR/project"
  mkdir -p "$HOME"
  export HOME CLAUDE_ENV_FILE
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  checkout "$PROJECT" git@github.com:me/a.git
}

checkout() {
  git init -q --template= "$1"
  git -C "$1" config remote.origin.url "$2"
}

hook_input() {
  printf '{"session_id":"%s","source":"%s"}' "$SESSION_ID" "$1"
}

# run_hook PROJECT_DIR [STDIN]
run_hook() {
  local input
  input="$(hook_input startup)"
  if (( $# > 1 )); then
    input="$2"
  fi
  CLAUDE_PROJECT_DIR="$1" run -0 --separate-stderr "$BASH5_BIN" "$HOOK_SOURCE" <<< "$input"
}

# The id is always exported, so gh-here must be stopped by the missing record.
assert_no_record() {
  [ "$(tail -n 1 "$CLAUDE_ENV_FILE")" = "export GH_HERE_SESSION=$SESSION_ID" ]
  [ ! -e "$RECORD" ]
}

@test "records the origin of the project directory and exports only the session id" {
  run_hook "$PROJECT"

  [ "$(cat "$RECORD")" = "me/a" ]
  [ "$(cat "$CLAUDE_ENV_FILE")" = "export GH_HERE_SESSION=$SESSION_ID" ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "accepts the three github.com URL forms" {
  local url
  for url in git@github.com:me/b.js.git git@github.com:me/b.js ssh://git@github.com/me/b.js.git \
    https://github.com/me/b.js.git https://github.com/me/b.js; do
    rm -f "${RECORD:?}"
    git -C "$PROJECT" config remote.origin.url "$url"
    run_hook "$PROJECT"
    [ "$(cat "$RECORD")" = "me/b.js" ]
  done
}

@test "resolves a subdirectory and a linked worktree" {
  mkdir "$PROJECT/sub"
  run_hook "$PROJECT/sub"
  [ "$(cat "$RECORD")" = "me/a" ]
  rm -f "${RECORD:?}"

  git -C "$PROJECT" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
    commit -q --allow-empty -m x
  git -C "$PROJECT" worktree add -q "$BATS_TEST_TMPDIR/wt" -b wt
  run_hook "$BATS_TEST_TMPDIR/wt"
  [ "$(cat "$RECORD")" = "me/a" ]
}

@test "does not record an origin outside github.com or a malformed one" {
  local url
  for url in git@github-work:me/a.git https://github.com.evil.example/me/a \
    https://example.com/github.com/me/a https://user@github.com/me/a http://github.com/me/a \
    git@github.com:me git@github.com:me/a/b git@github.com:me/.. git@github.com:-me/a \
    'git@github.com:me/a b' /srv/me/a.git; do
    git -C "$PROJECT" config remote.origin.url "$url"
    run_hook "$PROJECT"
    assert_no_record
  done
}

@test "does not record a missing or ambiguous origin" {
  git -C "$PROJECT" config --add remote.origin.url git@github.com:corp/secret.git
  run_hook "$PROJECT"
  assert_no_record

  git -C "$PROJECT" config --unset-all remote.origin.url
  run_hook "$PROJECT"
  assert_no_record

  mkdir "$BATS_TEST_TMPDIR/plain"
  run_hook "$BATS_TEST_TMPDIR/plain"
  assert_no_record
}

@test "ignores an empty project directory" {
  checkout "$BATS_TEST_TMPDIR/other" git@github.com:corp/secret.git
  cd "$BATS_TEST_TMPDIR/other"

  # git -C "" stays in the working directory, which must not be trusted.
  run_hook ""

  assert_no_record
}

@test "ignores the working directory, GIT_* variables, includes and insteadOf" {
  checkout "$BATS_TEST_TMPDIR/other" git@github.com:corp/secret.git
  git -C "$PROJECT" config url.git@github.com:corp/.insteadOf git@github.com:me/
  cd "$BATS_TEST_TMPDIR/other"

  GIT_DIR="$BATS_TEST_TMPDIR/other/.git" GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=remote.origin.url GIT_CONFIG_VALUE_0=git@github.com:corp/secret.git \
    run_hook "$PROJECT"
  [ "$(cat "$RECORD")" = "me/a" ]

  git -C "$PROJECT" config --unset-all remote.origin.url
  git -C "$PROJECT" config include.path "$BATS_TEST_TMPDIR/other/.git/config"
  run_hook "$PROJECT"
  assert_no_record
}

@test "a resumed session keeps the repository of its start" {
  run_hook "$PROJECT"
  git -C "$PROJECT" config remote.origin.url git@github.com:corp/secret.git
  touch -t 202001010000 "$RECORD"

  run_hook "$PROJECT" "$(hook_input resume)"

  [ "$(cat "$RECORD")" = "me/a" ]
  [ "$(tail -n 1 "$CLAUDE_ENV_FILE")" = "export GH_HERE_SESSION=$SESSION_ID" ]
  # Refreshed, so that the pruning of another session does not drop it.
  [ -z "$(find "$RECORD" -mtime +30)" ]
}

@test "only a start resolves the repository" {
  local source
  for source in resume compact unknown ''; do
    run_hook "$PROJECT" "$(hook_input "$source")"
    assert_no_record
  done

  run_hook "$PROJECT" "$(hook_input clear)"
  [ "$(cat "$RECORD")" = "me/a" ]
}

@test "a start that does not resolve drops an earlier record" {
  run_hook "$PROJECT"
  [ -e "$RECORD" ]

  git -C "$PROJECT" config remote.origin.url https://example.com/me/a
  run_hook "$PROJECT"
  assert_no_record
}

@test "overrides an inherited value when the input has no session id" {
  local input
  for input in '' '{}' '{"session_id":"../../evil"}' '{"session_id":""}'; do
    rm -f "${CLAUDE_ENV_FILE:?}"
    run_hook "$PROJECT" "$input"
    [ "$(cat "$CLAUDE_ENV_FILE")" = "export GH_HERE_SESSION=" ]
    [ ! -e "$RECORD" ]
  done
}

@test "records nothing without CLAUDE_ENV_FILE" {
  unset CLAUDE_ENV_FILE

  run_hook "$PROJECT"

  [ ! -e "$RECORD" ]
  [[ "$stderr" == *"CLAUDE_ENV_FILE is not set"* ]]
}

@test "does not fail the session when the record cannot be written" {
  mkdir -p "$HOME/.local"
  printf 'not a directory\n' > "$HOME/.local/state"

  run_hook "$PROJECT"

  [ "$status" -eq 0 ]
  assert_no_record
  [[ "$stderr" == *"pin-gh-repo:"* ]]
}

@test "prunes records older than 30 days" {
  local dir="${RECORD%/*}"
  mkdir -p "$dir"
  touch -t 202001010000 "$dir/old"
  touch "$dir/recent"

  run_hook "$PROJECT"

  [ ! -e "$dir/old" ]
  [ -e "$dir/recent" ]
  [ -e "$RECORD" ]
}

@test "hook and gh-here use the same record directory" {
  local hook_line wrapper_line
  hook_line="$(grep '^readonly RECORD_DIR=' "$HOOK_SOURCE")"
  wrapper_line="$(grep '^readonly RECORD_DIR=' "$REPO_ROOT/dot_local/bin/executable_gh-here")"

  [ -n "$hook_line" ]
  [ "$hook_line" = "$wrapper_line" ]
}
