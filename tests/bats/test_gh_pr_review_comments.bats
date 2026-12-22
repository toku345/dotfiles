#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0
load test_helper_bash5

# The filter is spelled out here instead of being read from the script: the
# command is allow-listed, so a change to what it sends must be a deliberate
# two-file edit.
EXPECTED_JQ_FILTER='.[] | {id, in_reply_to_id, pull_request_review_id, user: .user.login, path, line, original_line, created_at, html_url, diff_hunk, body} | tojson'

setup() {
  resolve_bash5
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  WRAPPER_SOURCE="$REPO_ROOT/dot_local/bin/executable_gh-pr-review-comments"
  FIXTURE="$BATS_TEST_DIRNAME/fixtures/gh_pr_review_comments/comments.json"
  REAL_JQ="$(type -P jq || true)"
  TEST_BIN="$BATS_TEST_TMPDIR/bin"
  GH_STUB_LOG="$BATS_TEST_TMPDIR/gh.log"
  mkdir -p "$TEST_BIN"

  export WRAPPER_SOURCE GH_STUB_LOG

  cat > "$TEST_BIN/gh-pr-review-comments" <<'EOF'
#!/usr/bin/env bash
exec "$BASH5_BIN" "$WRAPPER_SOURCE" "$@"
EOF
  cat > "$TEST_BIN/gh" <<'EOF'
#!/usr/bin/env bash
{
  printf 'GH_PAGER=%s\n' "${GH_PAGER-unset}"
  printf 'GH_FORCE_TTY=%s\n' "${GH_FORCE_TTY-unset}"
  printf 'ARGC=%d\n' "$#"
  index=0
  for arg in "$@"; do
    printf 'ARG[%d]=%s\n' "$index" "$arg"
    index=$((index + 1))
  done
} >> "$GH_STUB_LOG"
printf '%s\n' "${LC_ALL-unset}" > "$GH_STUB_LOG.locale"
exit "${GH_STUB_EXIT:-0}"
EOF
  chmod +x "$TEST_BIN/gh-pr-review-comments" "$TEST_BIN/gh"
  ln -s "$BASH5_BIN" "$TEST_BIN/bash"
  export PATH="$TEST_BIN:/usr/bin:/bin"
}

expected_log() {
  local endpoint="$1"
  cat <<EOF
GH_PAGER=cat
GH_FORCE_TTY=unset
ARGC=9
ARG[0]=api
ARG[1]=--hostname
ARG[2]=github.com
ARG[3]=--method
ARG[4]=GET
ARG[5]=--paginate
ARG[6]=--jq
ARG[7]=$EXPECTED_JQ_FILTER
ARG[8]=$endpoint
EOF
}

assert_rejected() {
  run -2 --separate-stderr gh-pr-review-comments "$@"

  [ "$status" -eq 2 ]
  [[ "$stderr" == gh-pr-review-comments:* ]]
  [ ! -e "$GH_STUB_LOG" ]
}

require_jq() {
  if [[ -z "$REAL_JQ" ]]; then
    printf 'jq is required for the filter tests\n' >&2
    return 1
  fi
}

@test "sends one fixed read-only request for a valid repository and number" {
  run --separate-stderr gh-pr-review-comments o/r 12

  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_LOG")" = "$(expected_log 'repos/o/r/pulls/12/comments?per_page=100')" ]
}

@test "accepts dots, underscores and hyphens in the repository name" {
  run --separate-stderr gh-pr-review-comments my-org/my_repo.js 7

  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_LOG")" = "$(expected_log 'repos/my-org/my_repo.js/pulls/7/comments?per_page=100')" ]
}

@test "caller environment cannot change the host, the pager or the arguments" {
  GH_PAGER=evil-pager PAGER=evil-pager GH_FORCE_TTY=1 GH_HOST=example.com GH_REPO=x/y \
    run --separate-stderr gh-pr-review-comments o/r 12

  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_LOG")" = "$(expected_log 'repos/o/r/pulls/12/comments?per_page=100')" ]
}

@test "rejects a wrong number of arguments without calling gh" {
  assert_rejected
  assert_rejected o/r
  assert_rejected o/r 12 extra
}

@test "rejects an invalid pull request number without calling gh" {
  assert_rejected o/r 0
  assert_rejected o/r 012
  assert_rejected o/r abc
  assert_rejected o/r '1;ls'
  assert_rejected o/r '1/../../issues'
  assert_rejected o/r -X
  assert_rejected o/r ''
  assert_rejected o/r $'1\n2'
  assert_rejected o/r '１２'
}

@test "rejects options without calling gh" {
  assert_rejected --method POST
  assert_rejected -X POST
  assert_rejected --jq .
  assert_rejected --hostname example.com
  assert_rejected -h 12
  assert_rejected o/r --help
}

@test "rejects an invalid repository without calling gh" {
  assert_rejected o 12
  assert_rejected o/r/x 12
  assert_rejected o/. 12
  assert_rejected o/.. 12
  assert_rejected 'o/r?x=1' 12
  assert_rejected '{owner}/{repo}' 12
  assert_rejected '-o/r' 12
  assert_rejected 'o/r#frag' 12
  assert_rejected 'o /r' 12
  assert_rejected '' 12
  assert_rejected $'o/r\nx/y' 12
  assert_rejected 'é/r' 12
  assert_rejected 'o/ré' 12
}

@test "rejects a non-ASCII byte under a single-byte locale" {
  # In this locale a bracket range such as [A-Za-z] matches byte 0xE9 unless the
  # script pins the C locale. Locales differ per host, so skip where it is absent.
  local single_byte_locale="sk_SK.ISO8859-2"
  locale -a | grep -qx "$single_byte_locale" || skip "locale $single_byte_locale is not installed"

  LC_ALL="$single_byte_locale" run -2 --separate-stderr gh-pr-review-comments $'\351/r' 12

  [ "$status" -eq 2 ]
  [ ! -e "$GH_STUB_LOG" ]
}

@test "validation does not change the locale gh inherits" {
  LC_ALL=en_US.UTF-8 run --separate-stderr gh-pr-review-comments o/r 12

  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_LOG.locale")" = "en_US.UTF-8" ]
}

@test "help prints usage without calling gh" {
  run --separate-stderr gh-pr-review-comments --help

  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: gh-pr-review-comments OWNER/REPO PR_NUMBER"* ]]
  [ ! -e "$GH_STUB_LOG" ]

  run --separate-stderr gh-pr-review-comments -h

  [ "$status" -eq 0 ]
  [ ! -e "$GH_STUB_LOG" ]
}

@test "help starts no external program" {
  local empty_bin="$BATS_TEST_TMPDIR/empty-bin"
  mkdir -p "$empty_bin"

  # With an empty PATH any external command fails, so usage must be builtin-only.
  run --separate-stderr /usr/bin/env PATH="$empty_bin" "$BASH5_BIN" "$WRAPPER_SOURCE" --help

  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: gh-pr-review-comments OWNER/REPO PR_NUMBER"* ]]
  [ -z "$stderr" ]
}

@test "gh exit status is preserved" {
  GH_STUB_EXIT=4 run -4 --separate-stderr gh-pr-review-comments o/r 12

  [ "$status" -eq 4 ]
  [ -e "$GH_STUB_LOG" ]
}

@test "missing gh fails with exit 127" {
  local empty_bin="$BATS_TEST_TMPDIR/empty-bin"
  mkdir -p "$empty_bin"

  # Narrow PATH for the wrapper only: bats' own `run` needs mktemp from PATH.
  run -127 --separate-stderr /usr/bin/env PATH="$empty_bin" "$BASH5_BIN" "$WRAPPER_SOURCE" o/r 12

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

  "$REAL_JQ" -r "$EXPECTED_JQ_FILTER" "$FIXTURE" > "$filtered"

  while IFS= read -r line; do
    printf '%s\n' "$line" | "$REAL_JQ" -e 'type == "object"' > /dev/null
    count=$((count + 1))
  done < "$filtered"
  [ "$count" -eq 3 ]

  [ "$("$REAL_JQ" -r '.id' "$filtered" | paste -sd, -)" = "101,102,103" ]
  [ "$("$REAL_JQ" -r 'keys_unsorted | join(",")' "$filtered" | sort -u)" = \
    "id,in_reply_to_id,pull_request_review_id,user,path,line,original_line,created_at,html_url,diff_hunk,body" ]
  [ "$("$REAL_JQ" -r 'select(.id == 101) | .user' "$filtered")" = "alice" ]
  [ "$("$REAL_JQ" -r 'select(.id == 102) | .in_reply_to_id' "$filtered")" = "101" ]
  [ "$("$REAL_JQ" -r 'select(.id == 103) | .line' "$filtered")" = "null" ]
  [ "$("$REAL_JQ" -r 'select(.id == 103) | .original_line' "$filtered")" = "40" ]
  [[ "$("$REAL_JQ" -r 'select(.id == 101) | .body' "$filtered")" == $'First line.\n\nSecond paragraph'* ]]
}

@test "filter emits nothing for a pull request without comments" {
  require_jq

  run --separate-stderr "$REAL_JQ" -r "$EXPECTED_JQ_FILTER" <<< '[]'

  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
