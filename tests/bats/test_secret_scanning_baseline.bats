#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.7.0
load test_helper_bash5

setup() {
  resolve_bash5
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
  PRE_COMMIT_HOOK="$REPO_ROOT/dot_git-template/hooks/executable_pre-commit"
  REPO_AUDIT="$REPO_ROOT/dot_local/bin/executable_repo-security-audit"
  STUB_DIR="$BATS_TEST_TMPDIR/stubs"
  mkdir -p "$STUB_DIR"
  ln -s "$BASH5_BIN" "$STUB_DIR/bash"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.local/bin"
  cp "$REPO_ROOT/dot_local/bin/executable_scan-staged-secrets" "$HOME/.local/bin/scan-staged-secrets"
  chmod +x "$HOME/.local/bin/scan-staged-secrets"
  export REPO_ROOT PRE_COMMIT_HOOK REPO_AUDIT STUB_DIR
}

write_gitleaks_stub() {
  cat > "$STUB_DIR/gitleaks" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" == version ]]; then
  printf '%s\n' "${GITLEAKS_STUB_VERSION-8.20.0}"
  exit "${GITLEAKS_VERSION_STATUS:-0}"
fi
printf '%s\n' "$*" >> "${GITLEAKS_STUB_LOG:?}"
exit "${GITLEAKS_STUB_STATUS:-0}"
STUB
  chmod +x "$STUB_DIR/gitleaks"
}

refute_grep() {
  local grep_status
  set +e
  grep "$@"
  grep_status="$?"
  set -e
  case "$grep_status" in
    0) return 1 ;;
    1) return 0 ;;
    *) return 2 ;;
  esac
}

write_gh_stub() {
  cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  *)
    if [ -n "${GH_STUB_LOG:-}" ]; then
      printf '%s\n' "$*" >> "$GH_STUB_LOG"
    fi
    ;;
esac
case "$1 $2" in
  "repo list")
    if [ -n "${GH_STUB_REPO_LIST_COUNT:-}" ]; then
      for ((i = 1; i <= GH_STUB_REPO_LIST_COUNT; i++)); do
        printf 'toku/repo%03d\tmain\tPRIVATE\tfalse\n' "$i"
      done
      exit 0
    fi
    printf 'toku/ok\tmain\tPRIVATE\tfalse\n'
    printf 'toku/fail\tmain\tPRIVATE\tfalse\n'
    ;;
  "repo clone")
    repo="$3"
    target="$4"
    if [ "${GH_STUB_CLONE_FAIL_REPO:-}" = "$repo" ]; then
      exit 1
    fi
    mkdir -p "$target"
    ;;
  "api user")
    printf 'toku\n'
    ;;
  "api repos/toku/ok/actions/permissions/workflow")
    printf 'read\n'
    ;;
  "api repos/toku/ok/environments")
    printf '0\n'
    ;;
  "api repos/toku/ok/contents/.github/workflows")
    printf '1\n'
    ;;
  "api repos/toku/ok/branches/main/protection")
    if [ "${GH_STUB_POSTURE_FAIL_FIELD:-}" = "bprot" ]; then
      printf 'gh: network denied\n' >&2
      exit 1
    fi
    printf 'gh: Not Found (HTTP 404)\n' >&2
    exit 1
    ;;
  "api repos/toku/ok")
    if [ "${GH_STUB_POSTURE_FAIL_FIELD:-}" = "repo" ]; then
      printf 'gh: network denied\n' >&2
      exit 1
    fi
    printf 'n/a\tn/a\n'
    ;;
  "api repos/toku/fail")
    if [ "${GH_STUB_POSTURE_FAIL:-}" = "1" ]; then
      printf 'gh: network denied\n' >&2
      exit 1
    fi
    printf 'n/a\tn/a\n'
    ;;
  "api "*)
    if [ "${GH_STUB_POSTURE_FAIL:-}" = "1" ]; then
      printf 'gh: network denied\n' >&2
      exit 1
    fi
    printf '0\n'
    ;;
  "secret list")
    if [ "${GH_STUB_POSTURE_FAIL_FIELD:-}" = "secrets" ]; then
      printf 'gh: network denied\n' >&2
      exit 1
    fi
    printf '0\n'
    ;;
  *)
    printf 'unsupported gh invocation: %s\n' "$*" >&2
    exit 2
    ;;
esac
STUB
  chmod +x "$STUB_DIR/gh"
}

@test "pre-commit hook warns and exits 0 when gitleaks is missing" {
  run --separate-stderr env PATH="$STUB_DIR" /bin/sh "$PRE_COMMIT_HOOK"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"gitleaks not on PATH; skipping local secret scan"* ]]
  [[ "$stderr" == *"Ensure this repo has CI or push protection configured separately"* ]]
}

@test "pre-commit hook delegates to gitleaks git with staged scan flags" {
  write_gitleaks_stub
  local log="$BATS_TEST_TMPDIR/gitleaks.log"

  run env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    GITLEAKS_STUB_LOG="$log" \
    /bin/sh "$PRE_COMMIT_HOOK"

  [ "$status" -eq 0 ]
  [ "$(cat "$log")" = "git --pre-commit --staged --redact --no-banner" ]
  run -42 env PATH="$STUB_DIR:/usr/bin:/bin" GITLEAKS_STUB_LOG="$log" GITLEAKS_STUB_STATUS=42 /bin/sh "$PRE_COMMIT_HOOK"
}

@test "pre-commit warns without scanning on old or unidentified gitleaks builds" {
  write_gitleaks_stub
  local log="$BATS_TEST_TMPDIR/gitleaks.log" version
  for version in 8.16.0 8.19.3 v8.9.1 "version is set by build process" ""; do
    run -0 --separate-stderr env PATH="$STUB_DIR:/usr/bin:/bin" GITLEAKS_STUB_LOG="$log" \
      GITLEAKS_STUB_VERSION="$version" /bin/sh "$PRE_COMMIT_HOOK"
    [[ "$stderr" == *"skipping local secret scan"*8.20.0* ]]
    [ ! -e "$log" ]
  done
}

@test "pre-commit propagates version failures and staged findings without retries" {
  write_gitleaks_stub
  local log="$BATS_TEST_TMPDIR/gitleaks.log"
  run -23 env PATH="$STUB_DIR:/usr/bin:/bin" GITLEAKS_STUB_LOG="$log" \
    GITLEAKS_VERSION_STATUS=23 /bin/sh "$PRE_COMMIT_HOOK"
  [ ! -e "$log" ]
  run -1 env PATH="$STUB_DIR:/usr/bin:/bin" GITLEAKS_STUB_LOG="$log" \
    GITLEAKS_STUB_VERSION=v8.30.1 GITLEAKS_STUB_STATUS=1 /bin/sh "$PRE_COMMIT_HOOK"
  [ "$(cat "$log")" = "git --pre-commit --staged --redact --no-banner" ]
}

@test "refute_grep propagates grep errors" {
  local workflow="$REPO_ROOT/.github/workflows/secret-scan.reusable.yml"

  run refute_grep -q '[' "$workflow"

  [ "$status" -eq 2 ]
}

@test "repo-security-audit history sweep fails closed on clone failure" {
  write_gh_stub
  write_gitleaks_stub
  local log="$BATS_TEST_TMPDIR/gitleaks.log"

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    REPO_AUDIT_OWNER=toku \
    GH_STUB_CLONE_FAIL_REPO=toku/fail \
    GITLEAKS_STUB_LOG="$log" \
    "$BASH5_BIN" "$REPO_AUDIT" --history-sweep

  [ "$status" -eq 2 ]
  [[ "$output" == *"ok   toku/ok"* ]]
  [[ "$output" != *"No leaks found across history"* ]]
  [[ "$stderr" == *"clone failed: toku/fail"* ]]
  [[ "$stderr" == *"History sweep incomplete"* ]]
}

@test "repo-security-audit history sweep fails when leaks are detected" {
  write_gh_stub
  write_gitleaks_stub
  local log="$BATS_TEST_TMPDIR/gitleaks.log"

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    REPO_AUDIT_OWNER=toku \
    GITLEAKS_STUB_LOG="$log" \
    GITLEAKS_STUB_STATUS=42 \
    "$BASH5_BIN" "$REPO_AUDIT" --history-sweep

  [ "$status" -eq 1 ]
  [[ "$output" == *"LEAK toku/ok"* ]]
  [[ "$output" == *"LEAK toku/fail"* ]]
  [[ "$output" != *"No leaks found across history"* ]]
  [[ "$stderr" == *"Leaks detected — rotate affected keys FIRST, then clean history."* ]]
}

@test "repo-security-audit posture accepts expected not-configured states" {
  write_gh_stub
  local log="$BATS_TEST_TMPDIR/gh.log"

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    REPO_AUDIT_OWNER=toku \
    GH_STUB_LOG="$log" \
    "$BASH5_BIN" "$REPO_AUDIT"

  [ "$status" -eq 0 ]
  [[ "$output" == *"toku/ok"* ]]
  [[ "$output" == *"no"* ]]
  [ -z "$stderr" ]
  [ "$(grep -c '^api repos/toku/ok --jq ' "$log")" -eq 1 ]
  [ "$(grep -c '^api repos/toku/fail --jq ' "$log")" -eq 1 ]
}

@test "repo-security-audit fails closed when repo listing hits the cap" {
  write_gh_stub

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    REPO_AUDIT_OWNER=toku \
    GH_STUB_REPO_LIST_COUNT=500 \
    "$BASH5_BIN" "$REPO_AUDIT"

  [ "$status" -eq 2 ]
  [[ "$stderr" == *"Repository listing reached the 500-repository cap"* ]]
  [[ "$stderr" == *"refusing partial audit"* ]]
}

@test "PR gitleaks workflows fail closed when trusted base fetch fails" {
  local workflow="$REPO_ROOT/.github/workflows/secret-scan.reusable.yml"

  refute_grep -Eq 'git fetch .*GITHUB_BASE_REF.*\|\| true' "$workflow"
  refute_grep -q 'AUTHORIZATION: bearer' "$workflow"
  grep -q 'x-access-token:%s' "$workflow"
  grep -q 'GITLEAKS_GIT_AUTH_HEADER="AUTHORIZATION: basic' "$workflow"
  grep -q -- '--config-env=http.https://github.com/.extraheader=GITLEAKS_GIT_AUTH_HEADER' "$workflow"
  grep -q 'Failed to fetch trusted base branch' "$workflow"
  grep -q 'refusing to fall back to default gitleaks rules' "$workflow"
  grep -q 'printf .*\[extend\].*useDefault = true' "$workflow"
  grep -q -- '--config /tmp/gitleaks-default.toml' "$workflow"
  grep -Fq "gitleaks git \"\${GITLEAKS_CONFIG_ARGS[@]}\" \"\$fixture_repo\"" "$workflow"
}

@test "security-checks delegates gitleaks to the reusable workflow" {
  local workflow="$REPO_ROOT/.github/workflows/security-checks.yml"

  grep -q 'uses: ./.github/workflows/secret-scan.reusable.yml' "$workflow"
  refute_grep -q 'GITLEAKS_CONFIG_ARGS=' "$workflow"
  refute_grep -q 'gitleaks git' "$workflow"
  refute_grep -q 'gitleaks-version:' "$workflow"
  refute_grep -q 'gitleaks-sha256-linux-x64:' "$workflow"
}

@test "reusable gitleaks workflow keeps scanner version and checksum non-overridable" {
  local workflow="$REPO_ROOT/.github/workflows/secret-scan.reusable.yml"

  refute_grep -q 'gitleaks-version:' "$workflow"
  refute_grep -q 'gitleaks-sha256-linux-x64:' "$workflow"
  refute_grep -q 'inputs.gitleaks-version' "$workflow"
  refute_grep -q 'inputs.gitleaks-sha256-linux-x64' "$workflow"
  grep -q 'GL_VER: "8.30.1"' "$workflow"
  grep -q 'GL_SHA: "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb"' "$workflow"
}

@test "repo-security-audit posture fails closed on GitHub API failure" {
  write_gh_stub

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    REPO_AUDIT_OWNER=toku \
    GH_STUB_POSTURE_FAIL=1 \
    "$BASH5_BIN" "$REPO_AUDIT"

  [ "$status" -eq 2 ]
  [[ "$output" == *"ERROR"* ]]
  [[ "$stderr" == *"posture check failed: toku/fail token"* ]]
  [[ "$stderr" == *"Posture audit incomplete"* ]]
}
