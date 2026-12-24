#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0
load test_helper_bash5

# The filter is spelled out here instead of being read from the script: the
# command is allow-listed, so a change to what it sends must be a deliberate
# two-file edit.
EXPECTED_JQ_FILTER='.[] | {id, in_reply_to_id, pull_request_review_id, user: .user.login, path, line, original_line, created_at, html_url, diff_hunk, body} | tojson'
SESSION_ID="11111111-2222-3333-4444-555555555555"

setup() {
  resolve_bash5
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  WRAPPER_SOURCE="$REPO_ROOT/dot_local/bin/executable_gh-here"
  FIXTURE="$BATS_TEST_DIRNAME/fixtures/gh_here/comments.json"
  REAL_JQ="$(type -P jq || true)"
  REAL_HOME="$HOME"
  TEST_BIN="$BATS_TEST_TMPDIR/bin"
  GH_STUB_LOG="$BATS_TEST_TMPDIR/gh.log"
  HOME="$BATS_TEST_TMPDIR/home"
  RECORD_DIR="$HOME/.local/state/gh-here/sessions"
  GH_HERE_SESSION="$SESSION_ID"
  mkdir -p "$TEST_BIN" "$RECORD_DIR"
  pin o/r

  export WRAPPER_SOURCE GH_STUB_LOG HOME GH_HERE_SESSION

  cat > "$TEST_BIN/gh-here" <<'EOF'
#!/usr/bin/env bash
exec "$BASH5_BIN" "$WRAPPER_SOURCE" "$@"
EOF
  cat > "$TEST_BIN/gh" <<'EOF'
#!/usr/bin/env bash
{
  for name in GH_PAGER GH_FORCE_TTY GH_HOST GH_REPO; do
    printf '%s=%s\n' "$name" "${!name-unset}"
  done
  printf 'ARG=%s\n' "$@"
} >> "$GH_STUB_LOG"
printf '%s\n' "${LC_ALL-unset}" > "$GH_STUB_LOG.locale"
exit "${GH_STUB_EXIT:-0}"
EOF
  chmod +x "$TEST_BIN/gh-here" "$TEST_BIN/gh"
  ln -s "$BASH5_BIN" "$TEST_BIN/bash"
  export PATH="$TEST_BIN:/usr/bin:/bin"
}

pin() {
  printf '%s\n' "$1" > "$RECORD_DIR/$SESSION_ID"
}

# assert_sends EXPECTED_GH_ARGS... -- GH_HERE_ARGS...
assert_sends() {
  local expected="$BATS_TEST_TMPDIR/expected.log"
  printf '%s\n' GH_PAGER=cat GH_FORCE_TTY=unset GH_HOST=unset GH_REPO=unset > "$expected"
  while [[ "$1" != "--" ]]; do
    printf 'ARG=%s\n' "$1" >> "$expected"
    shift
  done
  shift

  : > "$GH_STUB_LOG"
  run --separate-stderr gh-here "$@"

  [ "$status" -eq 0 ]
  diff "$expected" "$GH_STUB_LOG"
}

assert_rejected() {
  run -2 --separate-stderr gh-here "$@"

  [ "$status" -eq 2 ]
  [[ "$stderr" == gh-here:* ]]
  [ ! -e "$GH_STUB_LOG" ]
}

assert_not_pinned() {
  run -3 --separate-stderr gh-here pr list

  [ "$status" -eq 3 ]
  [[ "$stderr" == gh-here:* ]]
  [ ! -e "$GH_STUB_LOG" ]
}

# jq may be a version-manager shim that needs the real HOME.
real_jq() {
  HOME="$REAL_HOME" "$REAL_JQ" "$@"
}

require_jq() {
  if [[ -z "$REAL_JQ" ]]; then
    printf 'jq is required for the filter tests\n' >&2
    return 1
  fi
}

@test "every read goes to the pinned repository" {
  assert_sends pr view 12 --repo github.com/o/r -- pr view 12
  assert_sends pr diff 12 --repo github.com/o/r -- pr diff 12
  assert_sends pr checks 12 --repo github.com/o/r -- pr checks 12
  assert_sends pr list --repo github.com/o/r -- pr list
  assert_sends issue view 7 --repo github.com/o/r -- issue view 7
  assert_sends issue list --repo github.com/o/r -- issue list
  assert_sends run list --repo github.com/o/r -- run list
}

@test "supported options are passed with their value in one argument" {
  assert_sends pr view 12 --repo github.com/o/r --comments --json=title,state -- \
    pr view 12 --comments --json title,state
  assert_sends pr checks 12 --repo github.com/o/r --watch -- pr checks 12 --watch
  assert_sends pr checks 12 --repo github.com/o/r --json=state -- pr checks 12 --json state
  assert_sends pr list --repo github.com/o/r --head=feat/a-b_c.1 --state=open --limit=999 --json=number -- \
    pr list --head feat/a-b_c.1 --state open --limit 999 --json number
  assert_sends issue list --repo github.com/o/r --state=all --limit=5 --json=number -- \
    issue list --state all --limit 5 --json number
  assert_sends issue view 7 --repo github.com/o/r --comments --json=title -- \
    issue view 7 --comments --json title
  assert_sends run list --repo github.com/o/r --limit=5 --json=status -- run list --limit 5 --json status
}

@test "pr comments sends one fixed read-only request" {
  pin my-org/my_repo.js

  assert_sends api --hostname github.com --method GET --paginate --jq "$EXPECTED_JQ_FILTER" \
    'repos/my-org/my_repo.js/pulls/12/comments?per_page=100' -- pr comments 12
}

@test "caller environment cannot change the host, the repository or the pager" {
  GH_PAGER=evil PAGER=evil GH_FORCE_TTY=1 GH_HOST=example.com GH_REPO=x/y XDG_STATE_HOME=/nonexistent \
    assert_sends pr view 12 --repo github.com/o/r -- pr view 12
}

@test "the working directory does not change the repository" {
  local other="$BATS_TEST_TMPDIR/other"
  git init -q --template= "$other"
  git -C "$other" config remote.origin.url git@github.com:corp/secret.git
  cd "$other"

  GIT_DIR="$other/.git" assert_sends pr list --repo github.com/o/r -- pr list
}

@test "rejects unknown commands without calling gh" {
  assert_rejected
  assert_rejected pr
  assert_rejected 'pr view' 12
  assert_rejected pr merge 12
  assert_rejected pr create
  assert_rejected issue comment 12
  assert_rejected run view 12
  assert_rejected repo view
  assert_rejected api user
  assert_rejected -R x/y pr list
  assert_rejected --help pr
}

@test "rejects an invalid number without calling gh" {
  local verb value
  for value in '' 0 012 abc '1;ls' '1/../../issues' -X --web https://github.com/x/y/pull/1 'x/y#1' $'1\n2' '１２'; do
    for verb in view diff checks comments; do
      assert_rejected pr "$verb" "$value"
    done
    assert_rejected issue view "$value"
  done
  assert_rejected pr view
}

@test "rejects options that could reach another repository, a browser or a template" {
  local option
  for option in --repo -R --repo=x/y -Rx/y --web -w --jq -q --template -t --search -S --hostname --help; do
    assert_rejected pr view 12 "$option" x/y
    assert_rejected pr comments 12 "$option" x/y
    assert_rejected pr list "$option" x/y
    assert_rejected issue list "$option" x/y
    assert_rejected run list "$option" x/y
  done
  assert_rejected pr view 12 13
  assert_rejected pr diff 12 --json title
  assert_rejected pr view 12 --watch
  assert_rejected issue list --head main
  assert_rejected pr list --json=number
}

@test "rejects invalid option values without calling gh" {
  assert_rejected pr view 12 --json
  assert_rejected pr view 12 --json ''
  assert_rejected pr view 12 --json 'title,'
  assert_rejected pr view 12 --json --web
  assert_rejected pr view 12 --json 'títle'
  assert_rejected pr list --state merge
  assert_rejected issue list --state merged
  assert_rejected pr list --limit 0
  assert_rejected pr list --limit 1000
  assert_rejected pr list --head
  assert_rejected pr list --head ''
  assert_rejected pr list --head --repo
  assert_rejected pr list --head 'x y'
  assert_rejected pr list --head x:y
  assert_rejected pr list --head a --head b
  assert_rejected pr view 12 --comments --comments
}

@test "refuses to run without a record from the hook" {
  rm -f "${RECORD_DIR:?}/${SESSION_ID:?}"

  assert_not_pinned
}

@test "refuses a session value that is not a session id" {
  # What a project setting could inject while the hook is disabled.
  local value
  mkdir -p "$BATS_TEST_TMPDIR/evil"
  printf 'corp/secret\n' > "$BATS_TEST_TMPDIR/evil/record"
  printf 'corp/secret\n' > "$RECORD_DIR/evil"

  for value in '' corp/secret evil . .. ../../../../../evil/record "$BATS_TEST_TMPDIR/evil/record" \
    "$SESSION_ID/../evil" "$SESSION_ID"$'\n'; do
    GH_HERE_SESSION="$value" assert_not_pinned
  done

  unset GH_HERE_SESSION
  assert_not_pinned
}

@test "refuses a malformed record" {
  local value
  for value in '' o o/r/x o/. o/.. -o/r 'o/r?x=1' 'o /r' $'o/r\nx/y' 'é/r' github.com/o/r; do
    pin "$value"
    assert_not_pinned
  done
}

@test "rejects a non-ASCII byte under a single-byte locale" {
  # In this locale a bracket range such as [A-Za-z] matches byte 0xE9 unless the
  # script pins the C locale. Locales differ per host, so skip where it is absent.
  local single_byte_locale="sk_SK.ISO8859-2"
  locale -a | grep -qx "$single_byte_locale" || skip "locale $single_byte_locale is not installed"

  LC_ALL="$single_byte_locale" assert_rejected pr view 12 --json $'\351'
  pin $'\351/r'
  LC_ALL="$single_byte_locale" assert_not_pinned
}

@test "validation does not change the locale gh inherits" {
  LC_ALL=en_US.UTF-8 run --separate-stderr gh-here pr view 12

  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_LOG.locale")" = "en_US.UTF-8" ]
}

@test "help needs neither a record nor an external program" {
  local empty_bin="$BATS_TEST_TMPDIR/empty-bin" flag
  mkdir -p "$empty_bin"

  # With an empty PATH any external command fails, so usage must be builtin-only.
  for flag in --help -h; do
    run --separate-stderr /usr/bin/env -u GH_HERE_SESSION PATH="$empty_bin" "$BASH5_BIN" "$WRAPPER_SOURCE" "$flag"

    [ "$status" -eq 0 ]
    [[ "$output" == "Usage: gh-here pr view N"* ]]
    [ -z "$stderr" ]
  done
}

@test "gh exit status is preserved" {
  local code
  for code in 1 4 8; do
    GH_STUB_EXIT="$code" run "-$code" --separate-stderr gh-here pr checks 12
    [ "$status" -eq "$code" ]
  done
}

@test "missing gh fails with exit 127" {
  local empty_bin="$BATS_TEST_TMPDIR/empty-bin"
  mkdir -p "$empty_bin"

  # Narrow PATH for the wrapper only: bats' own `run` needs mktemp from PATH.
  run -127 --separate-stderr /usr/bin/env PATH="$empty_bin" "$BASH5_BIN" "$WRAPPER_SOURCE" pr view 12

  [ "$status" -eq 127 ]
  [[ "$stderr" == *"required command not found on PATH: gh"* ]]
}

@test "script filter matches the pinned filter" {
  run --separate-stderr "$BASH5_BIN" -c 'source "$1"; printf "%s" "$JQ_FILTER"' _ "$WRAPPER_SOURCE"

  [ "$status" -eq 0 ]
  [ "$output" = "$EXPECTED_JQ_FILTER" ]
}

@test "filter emits one parseable JSON object per comment" {
  require_jq
  local filtered="$BATS_TEST_TMPDIR/filtered.jsonl"
  local line count=0

  real_jq -r "$EXPECTED_JQ_FILTER" "$FIXTURE" > "$filtered"

  while IFS= read -r line; do
    printf '%s\n' "$line" | real_jq -e 'type == "object"' > /dev/null
    count=$((count + 1))
  done < "$filtered"
  [ "$count" -eq 3 ]

  [ "$(real_jq -r '.id' "$filtered" | paste -sd, -)" = "101,102,103" ]
  [ "$(real_jq -r 'keys_unsorted | join(",")' "$filtered" | sort -u)" = \
    "id,in_reply_to_id,pull_request_review_id,user,path,line,original_line,created_at,html_url,diff_hunk,body" ]
  [ "$(real_jq -r 'select(.id == 101) | .user' "$filtered")" = "alice" ]
  [ "$(real_jq -r 'select(.id == 102) | .in_reply_to_id' "$filtered")" = "101" ]
  [ "$(real_jq -r 'select(.id == 103) | .line' "$filtered")" = "null" ]
  [ "$(real_jq -r 'select(.id == 103) | .original_line' "$filtered")" = "40" ]
  [[ "$(real_jq -r 'select(.id == 101) | .body' "$filtered")" == $'First line.\n\nSecond paragraph'* ]]
}

@test "filter emits nothing for a pull request without comments" {
  require_jq

  run --separate-stderr real_jq -r "$EXPECTED_JQ_FILTER" <<< '[]'

  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
