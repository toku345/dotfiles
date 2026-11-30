#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0
load test_helper_bash5
load test_helper_reviewed_checks

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SOURCE="$REPO_ROOT/dot_local/bin/executable_brew-reviewed-cask-upgrade"
  TEST_HOME="$BATS_TEST_TMPDIR/home"
  TEST_BIN="$BATS_TEST_TMPDIR/bin"
  BREW_STUB_LOG="$BATS_TEST_TMPDIR/brew.log"
  BREW_STUB_ENV_LOG="$BATS_TEST_TMPDIR/brew-env.log"
  GH_STUB_LOG="$BATS_TEST_TMPDIR/gh.log"
  SMOKE_STUB_LOG="$BATS_TEST_TMPDIR/smoke.log"
  BREW_STUB_UPDATED="$BATS_TEST_TMPDIR/updated"
  BREW_STUB_UPGRADED="$BATS_TEST_TMPDIR/upgraded"
  BREW_STUB_INSTALLED_COUNT="$BATS_TEST_TMPDIR/installed-count"
  BREW_STUB_NAMED_COUNT="$BATS_TEST_TMPDIR/named-count"
  BREW_STUB_RECEIPT_COUNT="$BATS_TEST_TMPDIR/receipt-count"
  BREW_STUB_CASKROOM="$BATS_TEST_TMPDIR/Caskroom/codex"
  BREW_STUB_SIGNAL_MARKER="$BATS_TEST_TMPDIR/upgrade-started"
  BREW_STUB_SIGNAL_RESULT="$BATS_TEST_TMPDIR/upgrade-signal"
  YES_FILE="$BATS_TEST_TMPDIR/yes"
  NO_FILE="$BATS_TEST_TMPDIR/no"

  mkdir -p "$TEST_HOME/.homebrew" "$TEST_BIN" \
    "$BREW_STUB_CASKROOM/.metadata"
  cp "$REPO_ROOT/dot_homebrew/brew.env" "$TEST_HOME/.homebrew/brew.env"
  printf 'yes\n' >"$YES_FILE"
  printf 'no\n' >"$NO_FILE"
  : >"$BREW_STUB_LOG"
  : >"$BREW_STUB_ENV_LOG"
  : >"$GH_STUB_LOG"
  printf '0\n' >"$BREW_STUB_INSTALLED_COUNT"
  printf '0\n' >"$BREW_STUB_NAMED_COUNT"
  printf '0\n' >"$BREW_STUB_RECEIPT_COUNT"

  export SOURCE TEST_HOME TEST_BIN BREW_STUB_LOG BREW_STUB_ENV_LOG
  export GH_STUB_LOG SMOKE_STUB_LOG BREW_STUB_UPDATED BREW_STUB_UPGRADED
  export BREW_STUB_INSTALLED_COUNT BREW_STUB_NAMED_COUNT
  export BREW_STUB_RECEIPT_COUNT BREW_STUB_CASKROOM
  export BREW_STUB_SIGNAL_MARKER BREW_STUB_SIGNAL_RESULT
  export HOME="$TEST_HOME"
  unset XDG_CONFIG_HOME
  export TEST_PREFIX="$BATS_TEST_TMPDIR/prefix"
  resolve_bash5
  export PATH="$TEST_BIN:/usr/bin:/bin"
  export BREW_STUB_CASK="codex"

  cat >"$TEST_BIN/brew-reviewed-cask-upgrade" <<'EOF'
#!/bin/sh
exec "$BASH5_BIN" "$SOURCE" "$@"
EOF

  cat >"$TEST_BIN/smoke-command" <<'EOF'
#!/usr/bin/env bash
{
  printf 'argc=%s\n' "$#"
  for argument in "$@"; do
    printf '<%s>\n' "$argument"
  done
} >"$SMOKE_STUB_LOG"
exit "${SMOKE_STUB_STATUS:-0}"
EOF

  cat >"$TEST_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
if [[ "$*" == "auth status --hostname github.com" ]]; then
  if [[ "${GH_STUB_AUTH_STATUS:-0}" != "0" ]]; then
    printf '%s\n' "${GH_STUB_AUTH_ERROR:-gh auth diagnostic}" >&2
  fi
  exit "${GH_STUB_AUTH_STATUS:-0}"
fi
if [[ "${1:-}" == "api" ]]; then
  if [[ "${GH_STUB_API_STATUS:-0}" != "0" ]]; then
    printf '%s\n' "${GH_STUB_API_ERROR:-gh api diagnostic}" >&2
    exit "$GH_STUB_API_STATUS"
  fi
  asset_count=1
  [[ "${GH_STUB_ASSETS_MODE:-normal}" == missing ]] && asset_count=0
  [[ "${GH_STUB_ASSETS_MODE:-normal}" == ambiguous ]] && asset_count=2
  jq -nc \
    --arg tag "${GH_STUB_RELEASE_TAG:-v2.0.0}" \
    --arg release_url "${GH_STUB_RELEASE_URL:-https://github.com/openai/codex/releases/tag/v2.0.0}" \
    --arg published "${GH_STUB_PUBLISHED_AT:-2020-01-01T00:00:00Z}" \
    --arg published_mode "${GH_STUB_PUBLISHED_MODE:-string}" \
    --argjson draft "${GH_STUB_DRAFT:-false}" \
    --argjson prerelease "${GH_STUB_PRERELEASE:-false}" \
    --arg asset_name "${GH_STUB_ASSET_NAME:-codex.tar.gz}" \
    --arg asset_url "${GH_STUB_ASSET_URL:-https://github.com/openai/codex/releases/download/v2.0.0/codex.tar.gz}" \
    --arg digest "${GH_STUB_ASSET_DIGEST-sha256:2222222222222222222222222222222222222222222222222222222222222222}" \
    --arg created "${GH_STUB_ASSET_CREATED_AT-2020-01-01T00:00:00Z}" \
    --arg updated "${GH_STUB_ASSET_UPDATED_AT-2020-01-01T00:00:00Z}" \
    --argjson asset_count "$asset_count" \
    '{tag_name: $tag, html_url: $release_url, published_at: $published,
      draft: $draft, prerelease: $prerelease,
      assets: [range(0; $asset_count) | {name: $asset_name,
        browser_download_url: $asset_url, digest: $digest,
        created_at: $created, updated_at: $updated}]}
      | if $published_mode == "null" then .published_at = null
        elif $published_mode == "missing" then del(.published_at)
        else . end'
  exit 0
fi
exit 2
EOF

  cat >"$TEST_BIN/brew" <<'EOF'
#!/usr/bin/env bash
set -u

{
  first=1
  for argument in "$@"; do
    if (( first )); then first=0; else printf '\t'; fi
    printf '%s' "$argument"
  done
  printf '\n'
} >>"$BREW_STUB_LOG"

if [[ -n "${BREW_STUB_FD3_LOG:-}" ]] && { : >&3; } 2>/dev/null; then
  printf 'open\n' >>"$BREW_STUB_FD3_LOG"
fi

command_name="${1:-}"
shift || true
printf '%s\t%s\t%s\t%s\n' \
  "$command_name" \
  "${HOMEBREW_NO_INSTALL_CLEANUP-unset}" \
  "${HOMEBREW_NO_ENV_HINTS-unset}" \
  "$*" >>"$BREW_STUB_ENV_LOG"

safe_artifacts='[{"binary":["bin/codex"],"target":"/prefix/bin/codex"},{"generate_completions_from_executable":["bin/codex","completion",{"shells":["bash","fish","zsh"]}]},{"zap":[{"rmdir":"~/.codex"}]}]'
safe_receipt_artifacts='[{"binary":["bin/codex"]},{"generate_completions_from_executable":["bin/codex","completion",{"shells":["bash","fish","zsh"]}]},{"zap":[{"rmdir":"~/.codex"}]}]'
old_sha='1111111111111111111111111111111111111111111111111111111111111111'
new_sha='2222222222222222222222222222222222222222222222222222222222222222'

metadata_overrides() {
  local mode="$1"
  tap='homebrew/cask'
  installed='1.0.0'
  pinned=false
  deprecated=false
  disabled=false
  auto_updates=null
  version='2.0.0'
  sha256="$new_sha"
  url='https://github.com/openai/codex/releases/download/v2.0.0/codex.tar.gz'
  url_specs='{}'
  homepage='https://github.com/openai/codex'
  artifacts="$safe_artifacts"
  depends_on='{}'
  conflicts_with='null'
  container='null'
  rename='[]'

  case "$mode" in
    installed)
      version='1.0.0'
      sha256="$old_sha"
      ;;
    installed_drift)
      installed='0.9.0'
      version='1.0.0'
      sha256="$old_sha"
      ;;
    current)
      version='1.0.0'
      sha256="$old_sha"
      url='https://github.com/openai/codex/releases/download/v1.0.0/codex.tar.gz'
      ;;
    nonofficial) tap='vendor/tap' ;;
    uninstalled) installed=null ;;
    pinned) pinned=true ;;
    deprecated) deprecated=true ;;
    disabled) disabled=true ;;
    auto) auto_updates=true ;;
    auto_malformed) auto_updates='"false"' ;;
    latest) version='latest' ;;
    nocheck) sha256='no_check' ;;
    badsha) sha256='abc' ;;
    changedsha) sha256='3333333333333333333333333333333333333333333333333333333333333333' ;;
    changedartifacts) artifacts='[{"binary":["bin/codex"],"target":"/prefix/bin/codex"},{"manpage":["share/man/man1/codex.1"]}]' ;;
    dangerous) artifacts='[{"pkg":["tool.pkg"]}]' ;;
    unknown) artifacts='[{"binary":["bin/codex"]},{"future_artifact":["x"]}]' ;;
    dependency) depends_on='{"formula":["openssl@3"]}' ;;
    conflict) conflicts_with='{"cask":["other"]}' ;;
    urlspecs) url_specs='{"using":":post"}' ;;
    urlspecs_malformed) url_specs='false' ;;
    container) container='{"type":"zip"}' ;;
    rename) rename='["codex-renamed"]' ;;
    nongithub) url='https://vendor.example/codex-2.0.0.tar.gz' ;;
    tagarchive) url='https://github.com/openai/codex/archive/refs/tags/v2.0.0.tar.gz' ;;
  esac
}

print_metadata() {
  local mode="$1"
  local token="${2:-$BREW_STUB_CASK}"
  metadata_overrides "$mode"
  printf '{"formulae":[],"casks":[{"token":"%s","full_token":"%s","tap":"%s","version":%s,"sha256":%s,"auto_updates":%s,"installed":%s,"pinned":%s,"deprecated":%s,"disabled":%s,"url":"%s","url_specs":%s,"homepage":"%s","artifacts":%s,"depends_on":%s,"conflicts_with":%s,"container":%s,"rename":%s}]}\n' \
    "$token" "$token" "$tap" \
    "$(printf '%s' "$version" | jq -R .)" \
    "$(printf '%s' "$sha256" | jq -R .)" \
    "$auto_updates" \
    "$(if [[ "$installed" == null ]]; then printf null; else printf '%s' "$installed" | jq -R .; fi)" \
    "$pinned" "$deprecated" "$disabled" "$url" "$url_specs" "$homepage" \
    "$artifacts" "$depends_on" "$conflicts_with" "$container" "$rename"
}

case "$command_name" in
  --prefix) printf '%s\n' "$TEST_PREFIX"; exit 0 ;;
  --caskroom)
    count="$(cat "$BREW_STUB_RECEIPT_COUNT")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$BREW_STUB_RECEIPT_COUNT"
    receipt_version=1.0.0
    if [[ -L "$TEST_PREFIX/bin/codex" && -f "$BREW_STUB_UPGRADED" ]]; then receipt_version=2.0.0; fi
    receipt_artifacts="$safe_receipt_artifacts"
    receipt_tap_git_head=abc123
    if [[ "${BREW_STUB_RECEIPT_MODE:-safe}" == dangerous ]]; then
      receipt_artifacts='[{"pkg":["tool.pkg"]}]'
    fi
    if [[ "${BREW_STUB_RECEIPT_DRIFT:-false}" == true && "$count" -gt 1 ]]; then
      receipt_tap_git_head=def456
    fi
    if [[ "${BREW_STUB_RECEIPT_MISSING:-false}" == true ]]; then
      rm -f "$BREW_STUB_CASKROOM/.metadata/INSTALL_RECEIPT.json"
    else
      printf '{"source":{"tap":"homebrew/cask","tap_git_head":"%s","version":"%s"},"installed_on_request":true,"runtime_dependencies":{},"uninstall_artifacts":%s,"uninstall_flight_blocks":false}\n' \
        "$receipt_tap_git_head" "$receipt_version" "$receipt_artifacts" \
        >"$BREW_STUB_CASKROOM/.metadata/INSTALL_RECEIPT.json"
    fi
    printf '%s\n' "$BREW_STUB_CASKROOM"
    exit 0
    ;;
  config)
    cat <<'CONFIG'
HOMEBREW_CASK_OPTS: ["--require-sha"]
HOMEBREW_NO_AUTO_UPDATE: set
HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK: set
HOMEBREW_NO_INSTALL_UPGRADE: set
HOMEBREW_UPDATE_TO_TAG: set
HOMEBREW_VERIFY_ATTESTATIONS: set
CONFIG
    [[ "${BREW_STUB_EFFECTIVE_NO_ASK:-false}" == true ]] && printf 'HOMEBREW_NO_ASK: set\n'
    exit 0
    ;;
  developer)
    if [[ "${1:-}" == state ]]; then
      if [[ "${BREW_STUB_DEVELOPER_ENABLED:-false}" == true ]]; then
        printf 'Developer mode is enabled.\n'
      else
        printf 'Developer mode is disabled.\n'
      fi
      exit "${BREW_STUB_DEVELOPER_STATUS:-0}"
    fi
    exit 2
    ;;
  info)
    if [[ "$*" == *"--installed"* ]]; then
      count="$(cat "$BREW_STUB_INSTALLED_COUNT")"
      count=$((count + 1))
      printf '%s\n' "$count" >"$BREW_STUB_INSTALLED_COUNT"
      if [[ "${BREW_STUB_INSTALLED_MISSING:-false}" == true ]]; then
        printf '{"formulae":[],"casks":[]}\n'
      elif [[ "${BREW_STUB_INSTALLED_AMBIGUOUS:-false}" == true ]]; then
        printf '{"formulae":[],"casks":['
        print_metadata installed | jq -c '.casks[0]'
        printf ','
        print_metadata installed | jq -c '.casks[0]'
        printf ']}\n'
      else
        mode="${BREW_STUB_INSTALLED_MODE:-installed}"
        if [[ "${BREW_STUB_INSTALLED_DRIFT:-false}" == true && "$count" -gt 1 ]]; then
          mode=installed_drift
        elif [[ "${BREW_STUB_INSTALLED_DEFINITION_DRIFT:-false}" == true && "$count" -gt 1 ]]; then
          mode=candidate
        fi
        print_metadata "$mode"
      fi
      exit 0
    fi
    count="$(cat "$BREW_STUB_NAMED_COUNT")"
    count=$((count + 1))
    printf '%s\n' "$count" >"$BREW_STUB_NAMED_COUNT"
    mode="${BREW_STUB_CANDIDATE_MODE:-normal}"
    [[ "$mode" == normal ]] && mode='candidate'
    if [[ -e "$BREW_STUB_UPDATED" && -n "${BREW_STUB_POST_UPDATE_MODE:-}" ]]; then
      mode="$BREW_STUB_POST_UPDATE_MODE"
    fi
    if [[ ! -e "$BREW_STUB_UPGRADED" && "$count" -gt 2 \
      && -n "${BREW_STUB_PRE_UPGRADE_MODE:-}" ]]; then
      mode="$BREW_STUB_PRE_UPGRADE_MODE"
    fi
    token="$BREW_STUB_CASK"
    if [[ -e "$BREW_STUB_UPDATED" && -n "${BREW_STUB_POST_UPDATE_TOKEN:-}" ]]; then
      token="$BREW_STUB_POST_UPDATE_TOKEN"
    fi
    if [[ "${BREW_STUB_CURRENT:-false}" == true ]]; then
      mode=current
    fi
    if [[ -e "$BREW_STUB_UPGRADED" ]]; then
      if [[ "${BREW_STUB_POST_MODE:-normal}" != normal ]]; then
        mode="$BREW_STUB_POST_MODE"
      fi
      print_metadata "$mode" "$token" \
        | jq --arg installed "${BREW_STUB_POST_INSTALLED_VERSION:-2.0.0}" \
          '.casks[0].installed = $installed'
    else
      print_metadata "$mode" "$token"
    fi
    ;;
  update)
    : >"$BREW_STUB_UPDATED"
    exit "${BREW_STUB_UPDATE_STATUS:-0}"
    ;;
  outdated)
    case "${BREW_STUB_OUTDATED_MODE:-outdated}" in
      current)
        printf '{"formulae":[],"casks":[]}\n'
        exit 0
        ;;
      contradictory)
        printf '{"formulae":[],"casks":[]}\n'
        exit 1
        ;;
      malformed)
        printf 'not-json\n'
        exit 0
        ;;
      outdated)
        printf '{"formulae":[],"casks":[{"name":"%s","installed_versions":["1.0.0"],"current_version":"2.0.0","pinned":false}]}\n' "$BREW_STUB_CASK"
        exit 1
        ;;
    esac
    ;;
  upgrade)
    if [[ "$*" == *"--dry-run"* ]]; then
      [[ "${BREW_STUB_DRY_RUN_EMPTY:-false}" == true ]] || printf 'Would upgrade %s 1.0.0 -> 2.0.0%s\n' "$BREW_STUB_CASK" "${BREW_STUB_DRY_RUN_EXTRA:-}"
      exit "${BREW_STUB_DRY_RUN_STATUS:-0}"
    fi
    if [[ "${BREW_STUB_UPGRADE_READS_STDIN:-false}" == true ]] && IFS= read -r line; then
      printf '%s\n' "$line" >"$BREW_STUB_STDIN_FILE"
    fi
    if [[ "${BREW_STUB_BLOCK_UPGRADE:-false}" == true ]]; then
      : >"$BREW_STUB_SIGNAL_MARKER"
      trap 'printf INT >"$BREW_STUB_SIGNAL_RESULT"; exit 130' INT
      trap 'printf TERM >"$BREW_STUB_SIGNAL_RESULT"; exit 143' TERM
      while :; do sleep 0.05; done
    fi
    if [[ "${BREW_STUB_UPGRADE_STATUS:-0}" == 0 ]]; then
      : >"$BREW_STUB_UPGRADED"
      if [[ -L "$TEST_PREFIX/bin/codex" && "${BREW_STUB_KEEP_OLD_LINK:-false}" != true ]]; then
        rm -f "$TEST_PREFIX/bin/codex"
        ln -s "$BREW_STUB_CASKROOM/2.0.0/bin/codex" "$TEST_PREFIX/bin/codex"
      fi
    fi
    exit "${BREW_STUB_UPGRADE_STATUS:-0}"
    ;;
  *)
    printf 'unexpected brew command: %s\n' "$command_name" >&2
    exit 2
    ;;
esac
EOF

  # apply refuses a controlling terminal; tests replace that probe (and the
  # clock when APPLY_NOW is set) instead of depending on how bats was started.
  cat >"$TEST_BIN/cask-apply" <<'EOF'
#!/bin/sh
exec "$BASH5_BIN" -c '
  source "$SOURCE"
  br_has_controlling_terminal() { return 1; }
  if [ -n "${APPLY_NOW:-}" ]; then current_epoch() { printf "%s\n" "$APPLY_NOW"; }; fi
  main apply "$@"
' cask-apply "$@"
EOF

  cat >"$TEST_BIN/stdin-smoke" <<'EOF'
#!/usr/bin/env bash
if IFS= read -r line; then
  printf 'read:%s\n' "$line" >>"$SMOKE_STUB_LOG"
  exit 0
fi
printf 'stdin:eof\n' >>"$SMOKE_STUB_LOG"
exit 5
EOF

  ln -s "$(type -P jq)" "$TEST_BIN/jq"
  chmod +x "$TEST_BIN/brew-reviewed-cask-upgrade" "$TEST_BIN/brew" \
    "$TEST_BIN/gh" "$TEST_BIN/smoke-command" "$TEST_BIN/cask-apply" \
    "$TEST_BIN/stdin-smoke"
}

assert_log_order() {
  local previous=0 pattern line
  for pattern in "$@"; do
    line="$(grep -n -m1 -F "$pattern" "$BREW_STUB_LOG" | cut -d: -f1)"
    [[ -n "$line" ]]
    (( line > previous ))
    previous="$line"
  done
}

refute_log_contains() {
  ! grep -Fq -- "$1" "$BREW_STUB_LOG"
}

@test "successful Cask upgrade preserves arguments and strict command order" {
  run --separate-stderr brew-reviewed-cask-upgrade codex -- \
    smoke-command "two words" "*" <"$YES_FILE"

  [ "$status" -eq 0 ]
  grep -Fxq 'argc=2' "$SMOKE_STUB_LOG"
  grep -Fxq '<two words>' "$SMOKE_STUB_LOG"
  grep -Fxq '<*>' "$SMOKE_STUB_LOG"
  assert_log_order \
    'config' \
    $'developer\tstate' \
    $'info\t--cask\t--json=v2\tcodex' \
    $'info\t--cask\t--json=v2\t--installed' \
    'update' \
    $'outdated\t--cask\t--json=v2\tcodex' \
    $'upgrade\t--cask\t--dry-run\t--require-sha\t--no-quit\t--skip-cask-deps\tcodex' \
    $'upgrade\t--cask\t--no-ask\t--require-sha\t--no-quit\t--skip-cask-deps\tcodex'
  grep -Fq 'SHA-256: 222222222222' <<<"$output"
  grep -Fq 'generate_completions_from_executable' <<<"$output"
  grep -Fq 'Cooldown: eligible' <<<"$output"
  grep -Fq 'Installed Cask version verified: codex 2.0.0' <<<"$output"
  grep -Fq $'upgrade\t1\t1\t--cask --dry-run --require-sha --no-quit --skip-cask-deps codex' "$BREW_STUB_ENV_LOG"
  grep -Fq $'upgrade\t1\t1\t--cask --no-ask --require-sha --no-quit --skip-cask-deps codex' "$BREW_STUB_ENV_LOG"
  [[ "$stderr" == *"Pre-upgrade validation: passed"* ]]
  [[ "$stderr" == *"Upgrade command: completed"* ]]
  [[ "$stderr" == *"Post-upgrade validation: passed"* ]]
  [[ "$stderr" == *"Post-upgrade smoke check: passed"* ]]
  [[ "$stderr" == *"Overall: completed"* ]]
  [[ "$stderr" != *"Bottle verification:"* && "$stderr" != *"Vulnerability check:"* ]]
  [ "$(grep -c '^==> Result:' <<<"$stderr")" -eq 1 ]
}

@test "help and usage errors do not invoke Homebrew" {
  run brew-reviewed-cask-upgrade --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"A smoke command is always required"* ]]

  run brew-reviewed-cask-upgrade codex other -- smoke-command
  [ "$status" -eq 2 ]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "unavailable smoke command fails before Homebrew" {
  run -127 brew-reviewed-cask-upgrade codex -- missing-smoke
  [ "$status" -eq 127 ]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "cooldown exception requires one non-empty single-line reason" {
  run brew-reviewed-cask-upgrade --cooldown-exception "" codex -- smoke-command
  [ "$status" -eq 2 ]
  run brew-reviewed-cask-upgrade --cooldown-exception $'one\ntwo' codex -- smoke-command
  [ "$status" -eq 2 ]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "managed and effective policy drift fail before metadata update" {
  sed '/HOMEBREW_CASK_OPTS/d' "$HOME/.homebrew/brew.env" \
    >"$HOME/.homebrew/brew.env.tmp"
  mv "$HOME/.homebrew/brew.env.tmp" "$HOME/.homebrew/brew.env"
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  refute_log_contains $'update'

  cp "$REPO_ROOT/dot_homebrew/brew.env" "$HOME/.homebrew/brew.env"
  export BREW_STUB_EFFECTIVE_NO_ASK=true
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  refute_log_contains $'update'
}

@test "enabled developer mode fails before metadata update" {
  export BREW_STUB_DEVELOPER_ENABLED=true
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"developer mode must be disabled"* ]]
  refute_log_contains $'update'
}

@test "unsupported candidate metadata is rejected before brew update" {
  local mode
  for mode in nonofficial uninstalled pinned deprecated disabled auto auto_malformed latest \
    nocheck badsha dangerous unknown dependency conflict urlspecs urlspecs_malformed \
    container rename; do
    export BREW_STUB_CANDIDATE_MODE="$mode"
    run brew-reviewed-cask-upgrade codex -- smoke-command
    [ "$status" -eq 1 ]
    [[ "$output" == *"outside the strict supported scope"* ]]
    refute_log_contains $'update'
    unset BREW_STUB_CANDIDATE_MODE
    : >"$BREW_STUB_LOG"
  done
}

@test "unsafe or missing installed metadata is rejected before brew update" {
  export BREW_STUB_RECEIPT_MODE=dangerous
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"installed Cask receipt"* ]]
  refute_log_contains $'update'

  unset BREW_STUB_RECEIPT_MODE
  export BREW_STUB_RECEIPT_MISSING=true
  : >"$BREW_STUB_LOG"
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"INSTALL_RECEIPT.json is missing"* ]]
  refute_log_contains $'update'

  unset BREW_STUB_RECEIPT_MISSING
  export BREW_STUB_INSTALLED_MISSING=true
  : >"$BREW_STUB_LOG"
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing or ambiguous"* ]]
  refute_log_contains $'update'
}

@test "already-current Cask is a successful no-op after brew update" {
  export BREW_STUB_CURRENT=true
  export BREW_STUB_OUTDATED_MODE=current
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 0 ]
  [[ "$output" == *"already up to date"* ]]
  grep -Fxq 'update' "$BREW_STUB_LOG"
  refute_log_contains $'upgrade\t'
  [ ! -e "$SMOKE_STUB_LOG" ]
}

@test "empty outdated result fails when installed and candidate versions differ" {
  export BREW_STUB_OUTDATED_MODE=current
  run brew-reviewed-cask-upgrade codex -- smoke-command

  [ "$status" -eq 1 ]
  [[ "$output" == *"installed version differs from the candidate"* ]]
  refute_log_contains $'upgrade\t'
  [ ! -e "$SMOKE_STUB_LOG" ]
}

@test "outdated status and JSON disagreements fail closed" {
  export BREW_STUB_OUTDATED_MODE=contradictory
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"status and JSON disagree"* ]]
  refute_log_contains $'upgrade\t'

  export BREW_STUB_OUTDATED_MODE=malformed
  : >"$BREW_STUB_LOG"
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"malformed JSON"* ]]
}

@test "Cask identity drift after brew update fails before dry-run" {
  export BREW_STUB_POST_UPDATE_TOKEN=codex-renamed
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"identity changed"* ]]
  refute_log_contains $'upgrade\t'
}

@test "unsafe candidate metadata introduced by brew update fails before dry-run" {
  export BREW_STUB_POST_UPDATE_MODE=dangerous
  run brew-reviewed-cask-upgrade codex -- smoke-command

  [ "$status" -eq 1 ]
  [[ "$output" == *"candidate Cask metadata"* ]]
  grep -Fxq 'update' "$BREW_STUB_LOG"
  refute_log_contains $'upgrade\t--cask\t--dry-run'
}

@test "non-GitHub Cask requires a reasoned exception without requiring gh" {
  export BREW_STUB_CANDIDATE_MODE=nongithub
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a supported GitHub release URL"* ]]
  [ ! -s "$GH_STUB_LOG" ]

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "vendor release reviewed" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]
  [ ! -s "$GH_STUB_LOG" ]
}

@test "GitHub auth and API failures require an exception" {
  export GH_STUB_AUTH_STATUS=1
  run --separate-stderr brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gh auth diagnostic"* ]]
  [[ "$output" == *"GitHub CLI authentication failed"* ]]

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "release reviewed manually" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]

  unset GH_STUB_AUTH_STATUS
  export GH_STUB_API_STATUS=22
  run --separate-stderr brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gh api diagnostic"* ]]
  [[ "$output" == *"lookup failed with status 22"* ]]
}

@test "GitHub release lookup is pinned to github.com" {
  export GH_HOST=example.invalid
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 0 ]
  grep -Fxq 'auth status --hostname github.com' "$GH_STUB_LOG"
  grep -Fq 'api --hostname github.com ' "$GH_STUB_LOG"
}

@test "release asset must match URL, digest, and freshness metadata" {
  export GH_STUB_ASSET_DIGEST=sha256:3333333333333333333333333333333333333333333333333333333333333333
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"digest does not match the Cask SHA-256"* ]]

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "release reviewed manually" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"digest does not match the Cask SHA-256"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'

  export GH_STUB_ASSET_DIGEST=
  run brew-reviewed-cask-upgrade --cooldown-exception \
    "digestless asset reviewed manually" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]

  unset GH_STUB_ASSET_DIGEST
  export GH_STUB_ASSET_URL=https://github.com/openai/codex/releases/download/v2.0.0/other.tar.gz
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing, ambiguous"* ]]

  unset GH_STUB_ASSET_URL
  export GH_STUB_ASSETS_MODE=missing
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing, ambiguous"* ]]

  export GH_STUB_ASSETS_MODE=ambiguous
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing, ambiguous"* ]]
}

@test "explicit asset digest mismatch remains fatal with malformed release metadata" {
  local published_mode
  export GH_STUB_ASSET_DIGEST=sha256:3333333333333333333333333333333333333333333333333333333333333333

  for published_mode in null missing; do
    export GH_STUB_PUBLISHED_MODE="$published_mode"
    run brew-reviewed-cask-upgrade --cooldown-exception \
      "release reviewed manually" codex -- smoke-command <"$YES_FILE"

    [ "$status" -eq 1 ]
    [[ "$output" == *"digest does not match the Cask SHA-256"* ]]
    refute_log_contains $'upgrade\t--cask\t--no-ask'
  done
}

@test "tag archives require a reasoned manual exception" {
  export BREW_STUB_CANDIDATE_MODE=tagarchive
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"tag archives are not bound"* ]]

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "tag target reviewed manually" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]
}

@test "missing gh is an exception-eligible release condition" {
  local command_path no_gh_bin="$BATS_TEST_TMPDIR/no-gh-bin"
  mkdir "$no_gh_bin"
  for command_path in awk cat cmp grep mktemp rm; do
    ln -s "$(type -P "$command_path")" "$no_gh_bin/$command_path"
  done
  ln -s "$BASH5_BIN" "$no_gh_bin/bash"
  ln -s "$TEST_BIN/brew" "$no_gh_bin/brew"
  ln -s "$TEST_BIN/jq" "$no_gh_bin/jq"
  ln -s "$TEST_BIN/smoke-command" "$no_gh_bin/smoke-command"

  run env PATH="$no_gh_bin" "$BASH5_BIN" "$SOURCE" \
    --cooldown-exception \
    "release reviewed manually" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"GitHub CLI is unavailable"* ]]
  [[ "$output" != *"required command not found"* ]]
}

@test "new draft and prerelease gates fail closed without an exception" {
  export GH_STUB_PUBLISHED_AT=2999-01-01T00:00:00Z
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]

  export GH_STUB_PUBLISHED_AT=2020-01-01T00:00:00Z
  export GH_STUB_DRAFT=true
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"Release is a draft"* ]]

  unset GH_STUB_DRAFT
  export GH_STUB_PRERELEASE=true
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"marked as a prerelease"* ]]
}

@test "release field extraction failure stops before mutation" {
  export REAL_JQ_BIN
  REAL_JQ_BIN="$(readlink "$TEST_BIN/jq")"
  rm "$TEST_BIN/jq"
  cat >"$TEST_BIN/jq" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-r" && "${2:-}" == ".draft" ]]; then
  exit 42
fi
if [[ "${1:-}" == "-er" && "${2:-}" == *'.html_url'* \
  && "${2:-}" == *'.published_at'* && "${2:-}" == *'.draft'* \
  && "${2:-}" == *'.prerelease'* ]]; then
  exit 42
fi
exec "$REAL_JQ_BIN" "$@"
EOF
  chmod +x "$TEST_BIN/jq"

  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"Release fields could not be extracted"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'
}

@test "asset freshness uses the newest release or asset timestamp" {
  export GH_STUB_ASSET_UPDATED_AT=2999-01-01T00:00:00Z
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"asset freshness timestamp is in the future"* ]]

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "replacement asset reviewed" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]
}

@test "empty asset timestamps require a reasoned exception" {
  export GH_STUB_ASSET_CREATED_AT=
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"asset metadata is missing, ambiguous, or not bound"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "missing asset timestamp reviewed" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]
}

@test "malformed asset timestamps require a reasoned exception" {
  export GH_STUB_ASSET_UPDATED_AT=not-a-timestamp
  run brew-reviewed-cask-upgrade codex -- smoke-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"asset metadata is missing, ambiguous, or not bound"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'

  run brew-reviewed-cask-upgrade --cooldown-exception \
    "malformed asset timestamp reviewed" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: exception"* ]]
}

@test "48-hour cooldown boundary is exact" {
  run "$BASH5_BIN" -c '
    source "$SOURCE"
    JQ_BIN="$TEST_BIN/jq"
    evaluate_release_age 2020-01-01T00:00:00Z 1578009599
    (( RELEASE_AGE_SECONDS == COOLDOWN_SECONDS - 1 ))
  '
  [ "$status" -eq 0 ]

  run "$BASH5_BIN" -c '
    source "$SOURCE"
    JQ_BIN="$TEST_BIN/jq"
    evaluate_release_age 2020-01-01T00:00:00Z 1578009600
    (( RELEASE_AGE_SECONDS == COOLDOWN_SECONDS ))
  '
  [ "$status" -eq 0 ]
}

@test "an unnecessary exception is reported but does not weaken the flow" {
  run brew-reviewed-cask-upgrade --cooldown-exception \
    "reviewed" codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"eligible (exception not needed)"* ]]
}

@test "failed or empty dry-run stops before confirmation and upgrade" {
  export BREW_STUB_DRY_RUN_STATUS=3
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"dry-run failed"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'

  unset BREW_STUB_DRY_RUN_STATUS
  export BREW_STUB_DRY_RUN_EMPTY=true
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no reviewable output"* ]]
}

@test "rejection and EOF do not upgrade the Cask" {
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$NO_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"upgrade rejected"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'

  run brew-reviewed-cask-upgrade codex -- smoke-command </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"confirmation input ended"* ]]
  [[ "$output" != *"==> Result:"* ]]
}

@test "review, dry-run, and prompt display failures cannot continue" {
  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    TEMP_DIR="$(mktemp -d)"
    JQ_BIN="$TEST_BIN/jq"
    OUTDATED_INSTALLED=1.0.0
    OUTDATED_CANDIDATE=2.0.0
    CANDIDATE_SHA256=2222222222222222222222222222222222222222222222222222222222222222
    CANDIDATE_URL=https://github.com/openai/codex/releases/download/v2.0.0/codex.tar.gz
    RELEASE_GATE_STATUS=eligible
    printf "%s\n" "{\"casks\":[{\"artifacts\":[{\"binary\":[\"bin/codex\"]}]}]}" >"$TEMP_DIR/metadata.json"
    printf() {
      if [[ "$1" == "SHA-256: %s\\n" ]]; then
        return 42
      fi
      command printf "$@"
    }
    print_cask_review codex "$TEMP_DIR/metadata.json" 0 ""
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask review"* ]]

  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    BREW_BIN="$TEST_BIN/brew"
    TEMP_DIR="$(mktemp -d)"
    printf "plan\n" >"$TEMP_DIR/dry-run"
    cat() { return 42; }
    show_dry_run codex
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask dry-run"* ]]

  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    printf() {
      if [[ "$1" == "%s" && "${2:-}" == "Proceed with the displayed Cask metadata"* ]]; then
        return 42
      fi
      command printf "$@"
    }
    confirm_review codex
  ' <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask review confirmation prompt"* ]]
}

@test "status and stage display failures stop before mutation" {
  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    BREW_BIN="$TEST_BIN/brew"
    JQ_BIN="$TEST_BIN/jq"
    TEMP_DIR="$(mktemp -d)"
    INSTALLED_VERSION=1.0.0
    CANDIDATE_VERSION=1.0.0
    export BREW_STUB_OUTDATED_MODE=current
    printf() {
      if [[ "$1" == "%s\\n" && "${2:-}" == "Cask is already up to date:"* ]]; then
        return 42
      fi
      command printf "$@"
    }
    classify_outdated codex
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask status"* ]]

  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    BREW_BIN="$TEST_BIN/brew"
    JQ_BIN="$TEST_BIN/jq"
    TEMP_DIR="$(mktemp -d)"
    INSTALLED_VERSION=1.0.0
    CANDIDATE_VERSION=2.0.0
    printf() {
      if [[ "$1" == "Outdated Cask: %s %s -> %s\\n" ]]; then
        return 42
      fi
      command printf "$@"
    }
    classify_outdated codex
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask status"* ]]

  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    BREW_BIN="$TEST_BIN/brew"
    TEMP_DIR="$(mktemp -d)"
    printf() {
      if [[ "$1" == "%s\\n" && "${2:-}" == "==> Complete Cask dry-run" ]]; then
        return 42
      fi
      command printf "$@"
    }
    show_dry_run codex
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Cask dry-run heading"* ]]

  export STAGE_MARKER="$BATS_TEST_TMPDIR/stage-ran"
  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    run_managed() {
      : >"$STAGE_MARKER"
    }
    printf() {
      if [[ "$1" == "%s\\n" && "${2:-}" == "==> Upgrading codex" ]]; then
        return 42
      fi
      command printf "$@"
    }
    run_stage upgrade "Upgrading codex" true
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Upgrading codex stage"* ]]
  [ ! -e "$STAGE_MARKER" ]

  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    printf() {
      if [[ "$1" == "%s\\n" && "${2:-}" == "==> Updating Homebrew metadata" ]]; then
        return 42
      fi
      command printf "$@"
    }
    main codex -- smoke-command
  '
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"could not display the Homebrew update stage"* ]]
  refute_log_contains 'update'
}

@test "installed state drift before mutation fails closed" {
  export BREW_STUB_INSTALLED_DRIFT=true
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"installed Cask state changed before upgrade"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'
  [[ "$output" == *"Pre-upgrade validation: failed (exit 1)"* ]]
  [[ "$output" == *"Upgrade command: not run"* ]]
}

@test "current definition drift does not masquerade as installed-state drift" {
  export BREW_STUB_INSTALLED_DEFINITION_DRIFT=true
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 0 ]
  grep -Fq 'Installed Cask version verified: codex 2.0.0' <<<"$output"
}

@test "installed receipt drift before mutation fails closed" {
  export BREW_STUB_RECEIPT_DRIFT=true
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"installed Cask receipt changed before upgrade"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'
}

@test "reviewed candidate drift before mutation fails closed" {
  export BREW_STUB_PRE_UPGRADE_MODE=changedartifacts
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"reviewed candidate Cask safety metadata changed"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'
}

@test "URL specs introduced before mutation fail closed" {
  export BREW_STUB_PRE_UPGRADE_MODE=urlspecs
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"pre-upgrade candidate Cask metadata"* ]]
  [[ "$output" == *"outside the strict supported scope"* ]]
  refute_log_contains $'upgrade\t--cask\t--no-ask'
}

@test "upgrade failure stops post-check and smoke" {
  export BREW_STUB_UPGRADE_STATUS=7
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 7 ]
  [[ "$output" == *"failed with status 7"* ]]
  [ ! -e "$SMOKE_STUB_LOG" ]
  [[ "$output" == *"Upgrade command: failed (exit 7); installation state uncertain"* ]]
  [[ "$output" == *"Post-upgrade validation: not run"* ]]
  [[ "$output" == *"Overall: incomplete (exit 7)"* ]]
}

@test "post-upgrade metadata mismatch stops smoke and reports possible mutation" {
  export BREW_STUB_POST_MODE=changedsha
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cask safety metadata changed during upgrade"* ]]
  [ ! -e "$SMOKE_STUB_LOG" ]
  [[ "$output" == *"Upgrade command: completed"* ]]
  [[ "$output" == *"Post-upgrade validation: failed (exit 1)"* ]]
  [[ "$output" == *"Post-upgrade smoke check: not run"* ]]
}

@test "URL specs introduced during upgrade stop before smoke" {
  export BREW_STUB_POST_MODE=urlspecs
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"post-upgrade Cask metadata"* ]]
  [[ "$output" == *"outside the strict supported scope"* ]]
  [ ! -e "$SMOKE_STUB_LOG" ]
}

@test "post-upgrade old installed version stops smoke" {
  export BREW_STUB_POST_INSTALLED_VERSION=1.0.0
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"

  [ "$status" -eq 1 ]
  [[ "$output" == *"installed Cask version does not match the reviewed candidate"* ]]
  [ ! -e "$SMOKE_STUB_LOG" ]
}

@test "smoke failure is returned after the reviewed upgrade" {
  export SMOKE_STUB_STATUS=9
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 9 ]
  [[ "$output" == *"Running smoke command failed with status 9"* ]]
  [[ "$output" == *"Upgrade command: completed"* ]]
  [[ "$output" == *"Post-upgrade smoke check: failed (exit 9)"* ]]
}

@test "TERM during Cask upgrade is forwarded and returns 143" {
  local output_file="$BATS_TEST_TMPDIR/signal-output"
  local error_file="$BATS_TEST_TMPDIR/signal-error"
  local helper_pid status=0
  export BREW_STUB_BLOCK_UPGRADE=true

  brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE" \
    >"$output_file" 2>"$error_file" &
  helper_pid=$!
  for ((i = 0; i < 50; i++)); do
    [[ -e "$BREW_STUB_SIGNAL_MARKER" ]] && break
    sleep 0.05
  done
  [ -e "$BREW_STUB_SIGNAL_MARKER" ]
  kill -TERM "$helper_pid"
  if wait "$helper_pid"; then status=0; else status=$?; fi

  [ "$status" -eq 143 ]
  [ "$(cat "$BREW_STUB_SIGNAL_RESULT")" = TERM ]
  [ ! -e "$SMOKE_STUB_LOG" ]
  grep -Fq 'Upgrade command: interrupted (exit 143); installation state uncertain' "$error_file"
  grep -Fq 'Post-upgrade validation: not run' "$error_file"
  grep -Fq 'Overall: incomplete (exit 143)' "$error_file"
  [ "$(grep -c '^==> Result:' "$error_file")" -eq 1 ]
}

@test "TERM during managed-process launch is deferred, forwarded, and reaped" {
  local child_pid_file="$BATS_TEST_TMPDIR/launch-race-child"
  local signal_result="$BATS_TEST_TMPDIR/launch-race-signal"

  run env CHILD_PID_FILE="$child_pid_file" SIGNAL_RESULT="$signal_result" \
    "$BASH5_BIN" -c '
      source "$SOURCE"
      launch_race_child() {
        trap '\''printf TERM >"$SIGNAL_RESULT"; exit 143'\'' TERM
        printf "%s\n" "$BASHPID" >"$CHILD_PID_FILE"
        kill -TERM "$$"
        while :; do sleep 0.05; done
      }
      trap '\''handle_signal TERM 143'\'' TERM
      run_managed launch_race_child
    '

  [ "$status" -eq 143 ]
  [ "$(cat "$signal_result")" = TERM ]
  ! kill -0 "$(cat "$child_pid_file")" 2>/dev/null
}


@test "automatic Cask check follows the receipt binary through upgrade" {
  prepare_cask_auto_check
  make_reviewed_binary "$TEST_BIN/codex"
  run brew-reviewed-cask-upgrade codex <"$YES_FILE"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$SMOKE_STUB_LOG")" -eq 2 ]
  run ! grep -Fq "$TEST_BIN/codex" "$SMOKE_STUB_LOG"
  jq -e '.check.origin == "auto"' "$HOME/.config/brew-reviewed-upgrade/cask/codex.json"
}

@test "automatic Cask check rejects an old binary link after upgrade" {
  prepare_cask_auto_check
  export BREW_STUB_KEEP_OLD_LINK=true
  run brew-reviewed-cask-upgrade codex <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing PATH fallback"* ]]
  [ "$(wc -l <"$SMOKE_STUB_LOG")" -eq 1 ]
  [[ "$output" == *"Post-upgrade smoke check: not run (target validation failed)"* ]]
}

@test "Cask auto detection does not trust a same-name PATH binary" {
  make_reviewed_binary "$TEST_BIN/codex"
  run brew-reviewed-cask-upgrade codex
  [ "$status" -eq 2 ]
  [ ! -e "$SMOKE_STUB_LOG" ]
  refute_log_contains $'update'
}

@test "Cask zero-hour setting still rejects a digest mismatch" {
  run brew-reviewed-cask-upgrade --set-cooldown-hours 0 codex
  [ "$status" -eq 0 ]
  export GH_STUB_ASSET_DIGEST=sha256:1111111111111111111111111111111111111111111111111111111111111111
  run brew-reviewed-cask-upgrade codex -- smoke-command <"$YES_FILE"
  [ "$status" -eq 1 ]
  refute_log_contains $'upgrade\t'
}

@test "Cask saved manual check works without matching package and executable names" {
  remember_manual_check cask codex smoke-command "two words"
  run brew-reviewed-cask-upgrade codex <"$YES_FILE"
  [ "$status" -eq 0 ]
  grep -Fxq '<two words>' "$SMOKE_STUB_LOG"
}

@test "Cask temporary cleanup failure keeps the original operation status" {
  export TMPDIR="$BATS_TEST_TMPDIR"
  local operation_status
  for operation_status in 0 7; do
    export BREW_STUB_UPGRADE_STATUS="$operation_status"
    run "$BASH5_BIN" -c '
      source "$SOURCE"
      rm() { return 9; }
      main codex -- smoke-command
    ' <"$YES_FILE"
    if (( operation_status )); then [ "$status" -eq 7 ]; else [ "$status" -eq 1 ]; fi
    [[ "$output" == *"Temporary-file cleanup: failed (exit 9)"* ]]
    [[ "$output" != *"Overall: completed"* ]]
  done
}

@test "Cask result output failure cannot report a successful invocation" {
  run "$BASH5_BIN" -c '
    source "$SOURCE"
    printf() {
      if [[ ${2:-} == "Overall: completed" ]]; then return 42; fi
      command printf "$@"
    }
    main codex -- smoke-command
  ' <"$YES_FILE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Upgrade command: completed"* ]]
  [[ "$output" == *"Post-upgrade smoke check: passed"* ]]
  [[ "$output" == *"could not display the result summary"* ]]
}

# --- plan ---------------------------------------------------------------

plan_has() {
  jq -e "$1" <<<"$output" >/dev/null
}

recent_timestamp() {
  jq -nr 'now - 3600 | floor | strftime("%Y-%m-%dT%H:%M:%SZ")'
}

refute_plan_side_effects() {
  run ! grep -Fxq 'update' "$BREW_STUB_LOG"
  run ! grep -Fq -- '--no-ask' "$BREW_STUB_LOG"
  [ ! -e "$SMOKE_STUB_LOG" ]
  [ ! -e "$HOME/.config/brew-reviewed-upgrade" ]
}

@test "plan ready records the full plan on stdout without side effects" {
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- \
    smoke-command "two words" "" <"$YES_FILE"

  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -eq 1 ]
  plan_has '.schema_version == 1 and .kind == "cask" and .status == "ready"'
  plan_has '.token == "codex" and .tap == "homebrew/cask"'
  plan_has '.installed_version == "1.0.0" and .candidate_version == "2.0.0"'
  plan_has '.input == {target: "codex", no_check: false, cooldown_exception: false,
    command: ["smoke-command", "two words", ""]}'
  jq -e --arg cwd "$(pwd -P)" '.cwd == $cwd' <<<"$output"
  jq -e --arg smoke "$TEST_BIN/smoke-command" \
    '.check == {origin: "argument", argv: [$smoke, "two words", ""]}' <<<"$output"
  plan_has '.release.notes_url == "https://github.com/openai/codex/releases/tag/v2.0.0"'
  plan_has '.release.published_at == "2020-01-01T00:00:00Z"
    and .release.draft == false and .release.prerelease == false'
  plan_has '.release.asset == {created_at: "2020-01-01T00:00:00Z",
    updated_at: "2020-01-01T00:00:00Z", digest_matched: true}'
  plan_has '.release.unverified_reason == null'
  plan_has '.cooldown == {hours: 48, blocked_by: [], exception_covers: [],
    eligible_at: "2020-01-03T00:00:00Z"}'
  plan_has '.dry_run | contains("Would upgrade codex 1.0.0 -> 2.0.0")'
  plan_has '.verification == {attested_formulae: []}'
  plan_has '.snapshots.installed_state.installed == "1.0.0"
    and .snapshots.installed_receipt.source.version == "1.0.0"
    and .snapshots.candidate.sha256 == "2222222222222222222222222222222222222222222222222222222222222222"'
  [[ "$stderr" == *"==> Cask review"* && "$stderr" == *"Plan status: ready"* ]]
  [[ "$stderr" == *"Would upgrade codex"* ]]
  assert_log_order \
    'config' \
    $'developer\tstate' \
    $'info\t--cask\t--json=v2\tcodex' \
    $'outdated\t--cask\t--json=v2\tcodex' \
    $'upgrade\t--cask\t--dry-run\t--require-sha\t--no-quit\t--skip-cask-deps\tcodex'
  refute_plan_side_effects
}

@test "plan no_update stops before resolving the smoke command or querying GitHub" {
  export BREW_STUB_CURRENT=true BREW_STUB_OUTDATED_MODE=current
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- missing-smoke

  [ "$status" -eq 0 ]
  plan_has '.status == "no_update" and .installed_version == "1.0.0"
    and .candidate_version == "1.0.0"'
  plan_has '.input.command == ["missing-smoke"]'
  plan_has 'has("check") or has("release") or has("cooldown") or has("dry_run") | not'
  [ ! -s "$GH_STUB_LOG" ]
  run ! grep -Fq -- '--dry-run' "$BREW_STUB_LOG"
  refute_plan_side_effects
}

@test "plan needs_check reports each problem without querying GitHub" {
  run --separate-stderr brew-reviewed-cask-upgrade plan codex
  [ "$status" -eq 0 ]
  plan_has '.status == "needs_check" and .check == {problem: "none"}'
  plan_has 'has("release") or has("dry_run") | not'
  [ ! -s "$GH_STUB_LOG" ]
  [[ "$stderr" == *"a check command is needed (none)"* ]]

  remember_manual_check cask codex missing-reviewed-check --version
  run --separate-stderr brew-reviewed-cask-upgrade plan codex
  [ "$status" -eq 0 ]
  plan_has '.check == {problem: "saved_manual_unresolved"}'

  "$BASH5_BIN" -c '
    source "$SOURCE"
    JQ_BIN="$(type -P jq)"
    br_settings_init cask codex
    br_save_check auto /elsewhere/codex --version
  ' >/dev/null
  run --separate-stderr brew-reviewed-cask-upgrade plan codex
  [ "$status" -eq 0 ]
  plan_has '.check == {problem: "saved_auto_mismatch"}'
  [ ! -s "$GH_STUB_LOG" ]
}

@test "plan lists automatic candidates without probing or saving" {
  prepare_cask_auto_check
  run --separate-stderr brew-reviewed-cask-upgrade plan codex

  [ "$status" -eq 0 ]
  jq -e --arg path "$TEST_PREFIX/bin/codex" '
    .status == "ready"
      and .check == {origin: "auto", candidates: [[$path, "--version"], [$path, "version"]]}
  ' <<<"$output"
  refute_plan_side_effects
}

@test "plan saved checks keep their origin" {
  remember_manual_check cask codex smoke-command --flag
  run --separate-stderr brew-reviewed-cask-upgrade plan codex
  [ "$status" -eq 0 ]
  jq -e --arg smoke "$TEST_BIN/smoke-command" \
    '.check == {origin: "saved_manual", argv: [$smoke, "--flag"]}' <<<"$output"
  [ ! -e "$SMOKE_STUB_LOG" ]

  prepare_cask_auto_check
  "$BASH5_BIN" -c '
    source "$SOURCE"
    JQ_BIN="$(type -P jq)"
    br_settings_init cask codex
    br_save_check auto "$TEST_PREFIX/bin/codex" version
  ' >/dev/null
  run --separate-stderr brew-reviewed-cask-upgrade plan codex
  [ "$status" -eq 0 ]
  jq -e --arg path "$TEST_PREFIX/bin/codex" \
    '.check == {origin: "saved_auto", argv: [$path, "version"]}' <<<"$output"
  [ ! -e "$SMOKE_STUB_LOG" ]
}

@test "plan needs_exception records every blocked kind and stops before dry-run" {
  export GH_STUB_PUBLISHED_AT="$(recent_timestamp)" GH_STUB_DRAFT=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command

  [ "$status" -eq 0 ]
  plan_has '.status == "needs_exception"
    and .cooldown.blocked_by == ["draft", "age"]
    and .cooldown.exception_covers == []
    and (.cooldown.eligible_at | type) == "string"'
  plan_has 'has("dry_run") or has("snapshots") | not'
  [[ "$stderr" == *"Release is a draft"* ]]
  run ! grep -Fq -- '--dry-run' "$BREW_STUB_LOG"

  export GH_STUB_PUBLISHED_AT=2020-01-01T00:00:00Z GH_STUB_DRAFT=false GH_STUB_PRERELEASE=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["prerelease"] and (.cooldown | has("eligible_at") | not)'

  unset GH_STUB_PRERELEASE
  export BREW_STUB_CANDIDATE_MODE=nongithub
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["unverified"]
    and (.cooldown | has("eligible_at") | not)
    and .release.unverified_reason == "Cask download is not a supported GitHub release URL"'
}

@test "plan exception records covered kinds but never the reason" {
  export GH_STUB_PUBLISHED_AT="$(recent_timestamp)" GH_STUB_DRAFT=true
  run --separate-stderr brew-reviewed-cask-upgrade plan \
    --cooldown-exception "reviewed security fix" codex -- smoke-command

  [ "$status" -eq 0 ]
  plan_has '.status == "ready" and .input.cooldown_exception == true
    and .cooldown.blocked_by == ["draft", "age"]
    and .cooldown.exception_covers == ["draft", "age"]'
  [[ "$output" != *"reviewed security fix"* ]]
  [[ "$stderr" == *"Exception reason: reviewed security fix"* ]]
  [[ "$stderr" == *"Exception covers: draft age"* ]]

  unset GH_STUB_PUBLISHED_AT GH_STUB_DRAFT
  run --separate-stderr brew-reviewed-cask-upgrade plan \
    --cooldown-exception "not needed" codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.input.cooldown_exception == true and .cooldown.exception_covers == []'
  [[ "$stderr" == *"Cooldown: eligible (exception not needed)"* ]]
}

@test "plan records draft and prerelease alongside an unverified release" {
  export GH_STUB_ASSET_UPDATED_AT=2999-01-01T00:00:00Z GH_STUB_DRAFT=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.status == "needs_exception"
    and .cooldown.blocked_by == ["draft", "unverified"]'

  export GH_STUB_DRAFT=false GH_STUB_PRERELEASE=true
  run --separate-stderr brew-reviewed-cask-upgrade plan \
    --cooldown-exception "reviewed" codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.status == "ready"
    and .cooldown.exception_covers == ["prerelease", "unverified"]'
  [[ "$stderr" == *"Exception covers: prerelease unverified"* ]]
}

write_broken_release_stub() {
  mv "$TEST_BIN/gh" "$TEST_BIN/gh.real"
  cat >"$TEST_BIN/gh" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == api ]]; then
  printf '{broken\n'
  exit 0
fi
exec "$TEST_BIN/gh.real" "$@"
STUB
  chmod +x "$TEST_BIN/gh"
}

@test "plan records draft when published_at is null" {
  export GH_STUB_PUBLISHED_MODE=null GH_STUB_DRAFT=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["draft", "unverified"]'
  plan_has '.release.draft == true and .release.prerelease == false'
}

@test "plan records prerelease when published_at is null" {
  export GH_STUB_PUBLISHED_MODE=null GH_STUB_PRERELEASE=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["prerelease", "unverified"]'
  plan_has '.release.draft == false and .release.prerelease == true'
}

@test "plan keeps prerelease when the draft flag is invalid" {
  export GH_STUB_DRAFT='"true"' GH_STUB_PRERELEASE=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["prerelease", "unverified"]'
  plan_has '.release.draft == null and .release.prerelease == true'
}

@test "plan keeps draft when the prerelease flag is invalid" {
  export GH_STUB_DRAFT=true GH_STUB_PRERELEASE='"true"'
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["draft", "unverified"]'
  plan_has '.release.draft == true and .release.prerelease == null'
}

@test "plan ignores draft and prerelease from a release with another tag" {
  export GH_STUB_RELEASE_TAG=v9.0.0 GH_STUB_DRAFT=true GH_STUB_PRERELEASE=true
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["unverified"]'
  plan_has '.release.draft == null and .release.prerelease == null'
}

@test "broken release JSON for an asset keeps the digest reason" {
  write_broken_release_stub
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["unverified"]'
  plan_has '.release.unverified_reason
    == "GitHub Release asset digest could not be evaluated"'
}

@test "broken release JSON for a tag archive keeps the metadata reason" {
  export BREW_STUB_CANDIDATE_MODE=tagarchive
  write_broken_release_stub
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.cooldown.blocked_by == ["unverified"]'
  plan_has '.release.unverified_reason
    == "GitHub Release metadata is malformed or does not match the download tag"'
}

@test "plan keeps fetched asset fields when the release stays unverified" {
  export GH_STUB_ASSET_UPDATED_AT=2999-01-01T00:00:00Z
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command

  [ "$status" -eq 0 ]
  plan_has '.status == "needs_exception" and .cooldown.blocked_by == ["unverified"]
    and .release.asset == {created_at: "2020-01-01T00:00:00Z",
      updated_at: "2999-01-01T00:00:00Z", digest_matched: true}'
}

@test "plan digest mismatch fails without a plan even with an exception" {
  export GH_STUB_ASSET_DIGEST=sha256:3333333333333333333333333333333333333333333333333333333333333333
  run --separate-stderr brew-reviewed-cask-upgrade plan \
    --cooldown-exception "reason" codex -- smoke-command

  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"digest does not match"* ]]
}

@test "plan publishes nothing when temporary cleanup fails" {
  export TMPDIR="$BATS_TEST_TMPDIR"
  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    rm() { return 9; }
    main plan codex -- smoke-command
  '
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "plan does not leak its output descriptor to child processes" {
  export BREW_STUB_FD3_LOG="$BATS_TEST_TMPDIR/fd3.log"
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command
  [ "$status" -eq 0 ]
  plan_has '.status == "ready"'
  [ -s "$BREW_STUB_LOG" ]
  [ ! -e "$BREW_STUB_FD3_LOG" ]
}

@test "plan and apply help succeed without invoking Homebrew" {
  local subcommand option
  for subcommand in plan apply; do
    for option in -h --help; do
      run brew-reviewed-cask-upgrade "$subcommand" "$option"
      [ "$status" -eq 0 ]
      [[ "$output" == *"apply accepts only a ready plan"* ]]
    done
  done
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "plan usage errors do not invoke Homebrew" {
  run brew-reviewed-cask-upgrade plan
  [ "$status" -eq 2 ]
  run brew-reviewed-cask-upgrade plan codex other -- smoke-command
  [ "$status" -eq 2 ]
  run brew-reviewed-cask-upgrade plan --cooldown-exception "" codex
  [ "$status" -eq 2 ]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "a tap-qualified reserved name uses the interactive flow" {
  run brew-reviewed-cask-upgrade homebrew/cask/plan -- smoke-command <"$YES_FILE"
  [ "$status" -eq 0 ]
  grep -Fxq $'info\t--cask\t--json=v2\thomebrew/cask/plan' "$BREW_STUB_LOG"
  grep -Fxq 'update' "$BREW_STUB_LOG"
}

# --- apply --------------------------------------------------------------

file_sha() {
  if type -P sha256sum >/dev/null; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

reset_stub_state() {
  : >"$BREW_STUB_LOG"
  : >"$GH_STUB_LOG"
  printf '0\n' >"$BREW_STUB_INSTALLED_COUNT"
  printf '0\n' >"$BREW_STUB_NAMED_COUNT"
  printf '0\n' >"$BREW_STUB_RECEIPT_COUNT"
  rm -f "$SMOKE_STUB_LOG"
}

make_plan() {
  PLAN_PATH="$BATS_TEST_TMPDIR/plan.json"
  run --separate-stderr brew-reviewed-cask-upgrade plan "$@"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" >"$PLAN_PATH"
  PLAN_SHA="$(file_sha "$PLAN_PATH")"
  reset_stub_state
}

apply_plan() {
  run --separate-stderr cask-apply --plan "$PLAN_PATH" --plan-sha256 "$PLAN_SHA" "$@"
}

count_log() {
  grep -c -F -- "$1" "$BREW_STUB_LOG" || true
}

expect_drift() {
  local key="$1"
  shift
  reset_stub_state
  apply_plan "$@"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"state changed since the approved plan"*"$key"* ]]
  [ "$(count_log '--no-ask')" -eq 0 ]
}

@test "apply upgrades an approved plan without brew update" {
  make_plan codex -- smoke-command "two words" ""
  apply_plan

  [ "$status" -eq 0 ]
  grep -Fxq 'argc=2' "$SMOKE_STUB_LOG"
  grep -Fxq '<two words>' "$SMOKE_STUB_LOG"
  grep -Fxq '<>' "$SMOKE_STUB_LOG"
  [ "$(grep -cFx update "$BREW_STUB_LOG" || true)" -eq 0 ]
  assert_log_order \
    $'upgrade\t--cask\t--dry-run\t--require-sha\t--no-quit\t--skip-cask-deps\tcodex' \
    $'upgrade\t--cask\t--no-ask\t--require-sha\t--no-quit\t--skip-cask-deps\tcodex'
  [[ "$output" == *"Current state matches the approved plan"* ]]
  [[ "$output" == *"Installed Cask version verified: codex 2.0.0"* ]]
  [[ "$stderr" == *"Pre-upgrade validation: passed"* ]]
  [[ "$stderr" == *"Overall: completed"* ]]
}

@test "apply verifies the plan hash when TMPDIR contains a backslash" {
  export TMPDIR="$BATS_TEST_TMPDIR/back\\slash"
  mkdir -p "$TMPDIR"
  make_plan codex -- smoke-command
  apply_plan
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"Overall: completed"* ]]
}

@test "apply refuses a controlling terminal before reading the plan" {
  run --separate-stderr "$BASH5_BIN" -c '
    source "$SOURCE"
    br_has_controlling_terminal() { return 0; }
    main apply --plan "$1" --plan-sha256 "$2"
  ' _ "$BATS_TEST_TMPDIR/missing-plan.json" \
    0000000000000000000000000000000000000000000000000000000000000000

  [ "$status" -eq 2 ]
  [[ "$stderr" == *"without a controlling terminal"* ]]
  [[ "$stderr" != *"could not read the plan"* ]]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "apply usage errors do not invoke Homebrew" {
  run cask-apply --plan "$BATS_TEST_TMPDIR/plan.json"
  [ "$status" -eq 2 ]
  run cask-apply --plan a --plan b --plan-sha256 \
    0000000000000000000000000000000000000000000000000000000000000000
  [ "$status" -eq 2 ]
  run cask-apply --plan a --plan-sha256 abc
  [ "$status" -eq 2 ]
  run cask-apply --plan a --plan-sha256 \
    0000000000000000000000000000000000000000000000000000000000000000 --other
  [ "$status" -eq 2 ]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "apply rejects a mismatched or malformed plan before Homebrew" {
  local variant filter
  make_plan codex -- smoke-command
  cp "$PLAN_PATH" "$BATS_TEST_TMPDIR/good.json"

  run --separate-stderr cask-apply --plan "$PLAN_PATH" --plan-sha256 \
    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"SHA-256 does not match"* ]]

  for filter in '.schema_version = 2' '.kind = "formula"' \
    '.input.command = ["smoke-command", "a\u0000b"]' '.input.no_check = true' \
    '.cooldown.exception_covers = ["anything"]' \
    '.cooldown.exception_covers = ["draft age"]' \
    '.cooldown.exception_covers = "age"'; do
    variant="$BATS_TEST_TMPDIR/variant.json"
    jq -c "$filter" "$BATS_TEST_TMPDIR/good.json" >"$variant"
    run --separate-stderr cask-apply --plan "$variant" --plan-sha256 "$(file_sha "$variant")"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"plan is malformed"* ]]
  done
  cat "$BATS_TEST_TMPDIR/good.json" "$BATS_TEST_TMPDIR/good.json" >"$variant"
  run --separate-stderr cask-apply --plan "$variant" --plan-sha256 "$(file_sha "$variant")"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"plan is malformed"* ]]
  [ ! -s "$BREW_STUB_LOG" ]

  make_plan codex
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"accepts only a ready plan"* ]]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "plan and apply keep a trailing newline in the working directory" {
  local plain="$BATS_TEST_TMPDIR/work" newline="$BATS_TEST_TMPDIR/work"$'\n'
  mkdir -p "$plain" "$newline"
  cd "$newline"
  make_plan codex -- smoke-command
  jq -e --arg cwd "$(cd "$newline" && pwd -P && printf x)" \
    '.cwd + "\nx" == $cwd and (.cwd | endswith("\n"))' "$PLAN_PATH"

  cd "$plain"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"plan's working directory"* ]]
  [ "$(count_log '--no-ask')" -eq 0 ]

  cd "$newline"
  reset_stub_state
  apply_plan
  [ "$status" -eq 0 ]
}

# Some filesystems (APFS is expected to) reject names that are not valid UTF-8.
make_invalid_utf8_dir() {
  mkdir "$1" 2>/dev/null || skip "this filesystem rejects names that are not valid UTF-8"
}

write_path_check() {
  printf '#!/bin/sh\nprintf "ran\\n" >>"$SMOKE_STUB_LOG"\n' >"$1/path-check"
  chmod +x "$1/path-check"
}

assert_inexact_plan_rejected() {
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"$1 cannot be recorded exactly as JSON"* ]]
  [[ "$stderr" != *"jq --help"* ]]
}

@test "plan rejects a working directory that JSON cannot record exactly" {
  local dir="$BATS_TEST_TMPDIR/w"$'\xff'
  make_invalid_utf8_dir "$dir"
  cd "$dir"
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command

  assert_inexact_plan_rejected "a value"
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "apply rejects an inexact working directory that decodes like the plan's" {
  local invalid="$BATS_TEST_TMPDIR/w"$'\xff' replacement="$BATS_TEST_TMPDIR/w"$'\xef\xbf\xbd'
  make_invalid_utf8_dir "$invalid"
  mkdir "$replacement"
  cd "$replacement"
  make_plan codex -- smoke-command

  cd "$invalid"
  apply_plan
  [ ! -s "$BREW_STUB_LOG" ]
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"a value cannot be recorded exactly as JSON"* ]]
}

@test "plan and apply accept a real replacement character in the working directory" {
  local dir="$BATS_TEST_TMPDIR/w"$'\xef\xbf\xbd'
  mkdir "$dir"
  cd "$dir"
  make_plan codex -- smoke-command
  apply_plan
  [ "$status" -eq 0 ]
  [ "$(count_log '--no-ask')" -eq 1 ]
}

@test "plan rejects a target that JSON cannot record exactly" {
  run --separate-stderr brew-reviewed-cask-upgrade plan $'codex\xff' -- smoke-command

  assert_inexact_plan_rejected "a value"
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "plan rejects a command argument that JSON cannot record exactly" {
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- \
    smoke-command $'a\xff'

  assert_inexact_plan_rejected "a value"
}

@test "apply passes valid command arguments byte for byte" {
  local -a args=('日本語' $'\xef\xbf\xbd' '' $'line\nbreak\n')
  printf '#!/usr/bin/env bash\nprintf "%%s\\0" "$@" >"$SMOKE_STUB_LOG"\n' \
    >"$TEST_BIN/record-args"
  chmod +x "$TEST_BIN/record-args"
  make_plan codex -- record-args "${args[@]}"
  apply_plan

  [ "$status" -eq 0 ]
  printf '%s\0' "${args[@]}" >"$BATS_TEST_TMPDIR/expected-args"
  cmp "$BATS_TEST_TMPDIR/expected-args" "$SMOKE_STUB_LOG"
}

@test "plan rejects a resolved command path that JSON cannot record exactly" {
  local dir="$BATS_TEST_TMPDIR/p"$'\xff'
  make_invalid_utf8_dir "$dir"
  write_path_check "$dir"
  export PATH="$PATH:$dir"
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- path-check

  assert_inexact_plan_rejected "a value"
}

@test "apply rejects an inexact command path that decodes like the plan's" {
  local invalid="$BATS_TEST_TMPDIR/p"$'\xff' replacement="$BATS_TEST_TMPDIR/p"$'\xef\xbf\xbd'
  local base_path="$PATH"
  make_invalid_utf8_dir "$invalid"
  mkdir "$replacement"
  write_path_check "$invalid"
  write_path_check "$replacement"
  export PATH="$base_path:$replacement"
  make_plan codex -- path-check

  export PATH="$base_path:$invalid"
  apply_plan
  [ "$(count_log '--no-ask')" -eq 0 ]
  [ ! -e "$SMOKE_STUB_LOG" ]
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"a value cannot be recorded exactly as JSON"* ]]
  [[ "$stderr" != *"jq --help"* ]]
}

@test "plan rejects dry-run output that JSON cannot record exactly" {
  export BREW_STUB_DRY_RUN_EXTRA=$'\xff'
  run --separate-stderr brew-reviewed-cask-upgrade plan codex -- smoke-command

  assert_inexact_plan_rejected "the dry-run output"
}

@test "apply rejects inexact dry-run output that decodes like the plan's" {
  export BREW_STUB_DRY_RUN_EXTRA=$'\xef\xbf\xbd'
  make_plan codex -- smoke-command

  export BREW_STUB_DRY_RUN_EXTRA=$'\xff'
  apply_plan
  [ "$(count_log '--no-ask')" -eq 0 ]
  [ ! -e "$SMOKE_STUB_LOG" ]
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"the dry-run output cannot be recorded exactly as JSON"* ]]
}

@test "apply requires the plan's working directory and exception choice" {
  make_plan codex -- smoke-command
  cd "$BATS_TEST_TMPDIR"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"plan's working directory"* ]]
  cd - >/dev/null

  apply_plan --cooldown-exception "not approved"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"did not use a cooldown exception"* ]]

  make_plan --cooldown-exception "approved" codex -- smoke-command
  apply_plan
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"pass --cooldown-exception REASON"* ]]
  [ ! -s "$BREW_STUB_LOG" ]
}

@test "apply stops before upgrade when any compared field drifts" {
  local alt="$BATS_TEST_TMPDIR/alt-bin"
  make_plan codex -- smoke-command

  BREW_STUB_CANDIDATE_MODE=changedartifacts expect_drift snapshots
  GH_STUB_PUBLISHED_AT=2020-01-02T00:00:00Z expect_drift release
  GH_STUB_ASSET_CREATED_AT=2019-12-31T00:00:00Z expect_drift release
  GH_STUB_RELEASE_URL=https://github.com/openai/codex/releases/tag/v2.0.0-renamed \
    expect_drift release
  BREW_STUB_DRY_RUN_EXTRA=' (changed)' expect_drift dry_run

  reset_stub_state
  printf '1\n' >"$BREW_STUB_RECEIPT_COUNT"
  BREW_STUB_RECEIPT_DRIFT=true apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"state changed since the approved plan"*"snapshots"* ]]

  mkdir -p "$alt"
  cp "$TEST_BIN/smoke-command" "$alt/smoke-command"
  PATH="$alt:$PATH" expect_drift check

  brew-reviewed-cask-upgrade --set-cooldown-hours 24 codex >/dev/null
  expect_drift cooldown
  brew-reviewed-cask-upgrade --set-cooldown-hours default codex >/dev/null

  reset_stub_state
  apply_plan
  [ "$status" -eq 0 ]
}

@test "apply stops when normalizing either plan fails, including both at once" {
  local side
  make_plan codex -- smoke-command
  # "both" is the regression case: two empty results once compared as equal.
  for side in approved current both; do
    reset_stub_state
    FAIL_SIDE="$side" run --separate-stderr "$BASH5_BIN" -c '
      source "$SOURCE"
      br_has_controlling_terminal() { return 1; }
      plan_match_view() {
        case "$FAIL_SIDE" in
          both) return 1 ;;
          approved) [[ $1 != */approved-plan.json ]] || return 1 ;;
          current) [[ $1 == */approved-plan.json ]] || return 1 ;;
        esac
        "$JQ_BIN" -S -c "$PLAN_MATCH_VIEW" "$1"
      }
      main apply --plan "$1" --plan-sha256 "$2"
    ' _ "$PLAN_PATH" "$PLAN_SHA"

    [ "$status" -eq 1 ]
    [[ "$stderr" == *"could not normalize the"* ]]
    [ "$(count_log '--no-ask')" -eq 0 ]
    [ ! -e "$SMOKE_STUB_LOG" ]
  done
}

@test "apply stops when the package no longer needs the approved update" {
  make_plan codex -- smoke-command
  BREW_STUB_CURRENT=true BREW_STUB_OUTDATED_MODE=current apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"(now no_update)"* ]]
  [ "$(count_log '--no-ask')" -eq 0 ]
}

@test "apply drops an age exception that is no longer needed" {
  export GH_STUB_PUBLISHED_AT="$(recent_timestamp)"
  make_plan --cooldown-exception "reviewed fix" codex -- smoke-command
  jq -e '.cooldown.exception_covers == ["age"]' "$PLAN_PATH"

  APPLY_NOW=4102444800 apply_plan --cooldown-exception "reviewed fix"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Cooldown: eligible (exception not needed)"* ]]
}

@test "apply stops before dry-run on a blocked kind the plan did not cover" {
  export GH_STUB_PUBLISHED_AT="$(recent_timestamp)"
  make_plan --cooldown-exception "reviewed fix" codex -- smoke-command

  GH_STUB_DRAFT=true apply_plan --cooldown-exception "reviewed fix"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"now blocked by draft"* ]]
  [ "$(count_log '--dry-run')" -eq 0 ]

  reset_stub_state
  GH_STUB_ASSET_DIGEST=sha256:3333333333333333333333333333333333333333333333333333333333333333 \
    apply_plan --cooldown-exception "reviewed fix"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"digest does not match"* ]]
  [ "$(count_log '--dry-run')" -eq 0 ]

  unset GH_STUB_PUBLISHED_AT
  make_plan codex -- smoke-command
  GH_STUB_AUTH_STATUS=1 apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"now blocked by unverified"* ]]
  [ "$(count_log '--dry-run')" -eq 0 ]
}

@test "apply stops before dry-run when a malformed release becomes a draft" {
  export GH_STUB_PUBLISHED_MODE=null
  make_plan --cooldown-exception "reviewed" codex -- smoke-command
  jq -e '.cooldown.exception_covers == ["unverified"]' "$PLAN_PATH"

  export GH_STUB_DRAFT=true
  apply_plan --cooldown-exception "reviewed"
  [ "$(count_log '--no-ask')" -eq 0 ]
  [ "$(count_log '--dry-run')" -eq 0 ]
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"now blocked by draft, which the approved plan does not cover"* ]]
}

@test "apply does not pass terminal input to Homebrew or the smoke command" {
  export BREW_STUB_UPGRADE_READS_STDIN=true
  export BREW_STUB_STDIN_FILE="$BATS_TEST_TMPDIR/upgrade-stdin"
  make_plan codex -- stdin-smoke
  apply_plan <"$YES_FILE"

  [ "$status" -eq 5 ]
  [ "$(count_log '--no-ask')" -eq 1 ]
  [ ! -e "$BREW_STUB_STDIN_FILE" ]
  grep -Fxq 'stdin:eof' "$SMOKE_STUB_LOG"
}

@test "apply stops before upgrade when a saved check fails its probe" {
  remember_manual_check cask codex smoke-command --flag
  make_plan codex
  SMOKE_STUB_STATUS=3 apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"saved check failed"* ]]
  [ "$(count_log '--no-ask')" -eq 0 ]
}

@test "apply revalidates installed state after the probe" {
  remember_manual_check cask codex smoke-command --flag
  make_plan codex
  BREW_STUB_RECEIPT_DRIFT=true apply_plan
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"installed Cask receipt changed before upgrade"* ]]
  [[ "$stderr" == *"Pre-upgrade validation: failed"* ]]
  [ "$(count_log '--no-ask')" -eq 0 ]
}

@test "apply probes and saves an automatic check before upgrading" {
  prepare_cask_auto_check
  make_plan codex
  [ ! -e "$HOME/.config/brew-reviewed-upgrade" ]
  apply_plan

  [ "$status" -eq 0 ]
  jq -e --arg path "$TEST_PREFIX/bin/codex" \
    '.check == {origin: "auto", argv: [$path, "--version"]}' \
    "$HOME/.config/brew-reviewed-upgrade/cask/codex.json"
  [[ "$stderr" == *"Smoke target validation: passed"* ]]
  [[ "$stderr" == *"Overall: completed"* ]]
}

@test "apply rechecks the automatic target before every candidate probe" {
  prepare_cask_auto_check
  cat >"$BREW_STUB_CASKROOM/1.0.0/bin/codex" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$0" "$*" >>"$SMOKE_STUB_LOG"
ln -sfn "$BREW_STUB_CASKROOM/2.0.0/bin/codex" "$TEST_PREFIX/bin/codex"
exit 2
EOF
  make_plan codex
  apply_plan

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no longer belongs to the target"* ]]
  [ "$(wc -l <"$SMOKE_STUB_LOG")" -eq 1 ]
  [ "$(count_log '--no-ask')" -eq 0 ]
  [ ! -e "$HOME/.config/brew-reviewed-upgrade/cask/codex.json" ]
}

@test "apply skips the smoke command when the automatic target fails after upgrade" {
  prepare_cask_auto_check
  make_plan codex
  BREW_STUB_KEEP_OLD_LINK=true apply_plan

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"refusing PATH fallback"* ]]
  [[ "$stderr" == *"Post-upgrade smoke check: not run (target validation failed)"* ]]
  [[ "$stderr" == *"Overall: incomplete"* ]]
}

@test "TERM during apply upgrade is forwarded and returns 143" {
  local output_file="$BATS_TEST_TMPDIR/signal-output"
  local error_file="$BATS_TEST_TMPDIR/signal-error"
  local helper_pid status=0
  make_plan codex -- smoke-command
  export BREW_STUB_BLOCK_UPGRADE=true

  cask-apply --plan "$PLAN_PATH" --plan-sha256 "$PLAN_SHA" \
    >"$output_file" 2>"$error_file" &
  helper_pid=$!
  for ((i = 0; i < 100; i++)); do
    [[ -e "$BREW_STUB_SIGNAL_MARKER" ]] && break
    sleep 0.05
  done
  [ -e "$BREW_STUB_SIGNAL_MARKER" ]
  kill -TERM "$helper_pid"
  if wait "$helper_pid"; then status=0; else status=$?; fi

  [ "$status" -eq 143 ]
  [ "$(cat "$BREW_STUB_SIGNAL_RESULT")" = TERM ]
  [ ! -e "$SMOKE_STUB_LOG" ]
  grep -Fq 'Upgrade command: interrupted (exit 143)' "$error_file"
  grep -Fq 'Overall: incomplete (exit 143)' "$error_file"
}
