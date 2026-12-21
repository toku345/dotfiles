#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd -P "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  SCRIPT="$REPO_ROOT/.agents/skills/homebrew-update/scripts/classify_casks.py"
  TEST_BIN="$BATS_TEST_TMPDIR/bin"
  STUB_DIR="$BATS_TEST_TMPDIR/stub"
  JQ_BIN="$(type -P jq)" || {
    printf 'Required test dependency missing: jq\n' >&2
    return 1
  }
  PYTHON3_BIN="$(type -P python3)" || {
    printf 'Required test dependency missing: python3\n' >&2
    return 1
  }
  mkdir -p "$TEST_BIN" "$STUB_DIR"
  ln -s "$JQ_BIN" "$TEST_BIN/jq"
  ln -s "$PYTHON3_BIN" "$TEST_BIN/python3"
  export REPO_ROOT SCRIPT TEST_BIN STUB_DIR JQ_BIN PYTHON3_BIN
  export PATH="$TEST_BIN:/usr/bin:/bin"

  cat >"$TEST_BIN/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
shift || true
case "$cmd" in
  list)
    if [[ -f "$STUB_DIR/list.stderr" ]]; then
      cat "$STUB_DIR/list.stderr" >&2
    fi
    if [[ -f "$STUB_DIR/list.stdout" ]]; then
      cat "$STUB_DIR/list.stdout"
    fi
    exit "$(cat "$STUB_DIR/list.status" 2>/dev/null || printf '0')"
    ;;
  info)
    if [[ -f "$STUB_DIR/info.stderr" ]]; then
      cat "$STUB_DIR/info.stderr" >&2
    fi
    if [[ -f "$STUB_DIR/info.stdout" ]]; then
      cat "$STUB_DIR/info.stdout"
    fi
    exit "$(cat "$STUB_DIR/info.status" 2>/dev/null || printf '0')"
    ;;
  outdated)
    if [[ -f "$STUB_DIR/outdated.stderr" ]]; then
      cat "$STUB_DIR/outdated.stderr" >&2
    fi
    if [[ -f "$STUB_DIR/outdated.stdout" ]]; then
      cat "$STUB_DIR/outdated.stdout"
    fi
    exit "$(cat "$STUB_DIR/outdated.status" 2>/dev/null || printf '0')"
    ;;
  *)
    printf 'unexpected brew command: %s\n' "$cmd" >&2
    exit 2
    ;;
esac
EOF
  chmod +x "$TEST_BIN/brew"
}

sha256_ok='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

write_list() {
  printf '%s\n' "$@" >"$STUB_DIR/list.stdout"
}

write_empty_inventory() {
  : >"$STUB_DIR/list.stdout"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/info.stdout"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
}

cask_json() {
  local token="$1"
  local installed="$2"
  local version="$3"
  local tap="${4-homebrew/cask}"
  local sha256="${5-$sha256_ok}"
  local auto_updates="${6-null}"
  local artifacts="${7-}"
  local depends_on="${8-}"
  local url="${9-https://example.invalid/$token-$version.tar.gz}"
  local deprecated="${10-false}"
  local disabled="${11-false}"
  local replacement_cask="${12-null}"
  if [[ -z "$artifacts" ]]; then
    artifacts="$(jq -nc --arg token "$token" '[{binary: ["bin/" + $token]}]')"
  fi
  if [[ -z "$depends_on" ]]; then
    depends_on='{}'
  fi
  jq -nc \
    --arg token "$token" \
    --arg installed "$installed" \
    --arg version "$version" \
    --arg tap "$tap" \
    --arg sha256 "$sha256" \
    --argjson auto_updates "$auto_updates" \
    --argjson artifacts "$artifacts" \
    --argjson depends_on "$depends_on" \
    --arg url "$url" \
    --argjson deprecated "$deprecated" \
    --argjson disabled "$disabled" \
    --argjson replacement_cask "$replacement_cask" \
    '{
      token: $token,
      full_token: $token,
      tap: $tap,
      installed: $installed,
      version: $version,
      sha256: $sha256,
      auto_updates: $auto_updates,
      artifacts: $artifacts,
      depends_on: $depends_on,
      url: $url,
      container: null,
      deprecated: $deprecated,
      disabled: $disabled,
      deprecation_replacement_cask: $replacement_cask,
      deprecation_replacement_formula: null,
      disable_replacement_cask: null,
      disable_replacement_formula: null
    }'
}

write_info() {
  local joined=""
  local item
  for item in "$@"; do
    if [[ -n "$joined" ]]; then
      joined+=","
    fi
    joined+="$item"
  done
  printf '{"formulae":[],"casks":[%s]}\n' "$joined" >"$STUB_DIR/info.stdout"
}

write_outdated() {
  local joined=""
  local item
  for item in "$@"; do
    if [[ -n "$joined" ]]; then
      joined+=","
    fi
    joined+="$item"
  done
  printf '{"formulae":[],"casks":[%s]}\n' "$joined" >"$STUB_DIR/outdated.stdout"
}

outdated_json() {
  jq -nc --arg name "$1" --arg installed "$2" --arg current "$3" \
    '{name: $name, installed_versions: [$installed], current_version: $current, pinned: false}'
}

run_classify() {
  run --separate-stderr python3 "$SCRIPT"
}

@test "empty inventory prints Cask なし and exits 0" {
  write_empty_inventory
  run_classify
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  grep -Fqx $'name\tinstalled\tcandidate\thandling\treason' <<<"$output"
  grep -Fqx 'Cask なし' <<<"$output"
}

@test "list name missing from info is 要確認" {
  write_list ghost
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/info.stdout"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'ghost\t-\t-\t要確認\t' <<<"$output"
  grep -F 'brew info にない' <<<"$output"
}

@test "info name missing from list is 要確認" {
  : >"$STUB_DIR/list.stdout"
  write_info "$(cask_json extra 1.0.0 1.0.0)"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'extra\t1.0.0\t1.0.0\t要確認\t' <<<"$output"
  grep -F 'brew list にない' <<<"$output"
}

@test "outdated name missing from list and info is 要確認" {
  write_empty_inventory
  write_outdated "$(outdated_json stray 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'stray\t1.0.0\t2.0.0\t要確認\t' <<<"$output"
  grep -F 'brew list にない' <<<"$output"
  grep -F 'brew info にない' <<<"$output"
}

@test "empty tap is 要確認" {
  write_list orphan
  write_info "$(cask_json orphan 1.0.0 2.0.0 "")"
  write_outdated "$(outdated_json orphan 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'orphan\t1.0.0\t2.0.0\t要確認\t' <<<"$output"
  grep -F 'tap が空' <<<"$output"
}

@test "installed version mismatch between info and outdated is 要確認" {
  write_list app
  write_info "$(cask_json app 1.0.0 2.0.0)"
  write_outdated "$(outdated_json app 1.1.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '要確認' <<<"$output"
  grep -F '導入版が一致しない' <<<"$output"
}

@test "brew list failure exits non-zero and does not report no candidates" {
  write_empty_inventory
  printf '1\n' >"$STUB_DIR/list.status"
  printf 'Error: list failed\n' >"$STUB_DIR/list.stderr"
  run_classify
  [ "$status" -eq 1 ]
  grep -F '失敗した' <<<"$stderr"
  ! grep -F 'Cask なし' <<<"$output"
}

@test "invalid info JSON exits non-zero" {
  write_empty_inventory
  printf 'not-json\n' >"$STUB_DIR/info.stdout"
  run_classify
  [ "$status" -eq 1 ]
  grep -F 'JSON として読めない' <<<"$stderr"
}

@test "stderr warning on outdated exits non-zero" {
  write_empty_inventory
  printf 'Warning: skipped unreadable cask\n' >"$STUB_DIR/outdated.stderr"
  run_classify
  [ "$status" -eq 1 ]
  grep -F '標準エラーがある' <<<"$stderr"
}

@test "pkg artifact is individual review" {
  write_list virtualbox
  write_info "$(cask_json virtualbox 7.0.0 7.1.0 homebrew/cask "$sha256_ok" null '[{"pkg":["VirtualBox.pkg"]}]')"
  write_outdated "$(outdated_json virtualbox 7.0.0 7.1.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'virtualbox\t7.0.0\t7.1.0\t個別確認\t' <<<"$output"
  grep -F 'pkg' <<<"$output"
}

@test "installer artifact is individual review" {
  write_list tool
  write_info "$(cask_json tool 1.0.0 2.0.0 homebrew/cask "$sha256_ok" null '[{"installer":[{"manual":"Install.app"}]}]')"
  write_outdated "$(outdated_json tool 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'installer' <<<"$output"
}

@test "uninstall script is individual review" {
  write_list tool
  write_info "$(cask_json tool 1.0.0 2.0.0 homebrew/cask "$sha256_ok" null '[{"uninstall":[{"script":{"executable":"uninstall.sh"}}]}]')"
  write_outdated "$(outdated_json tool 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'アンインストール時の script' <<<"$output"
}

@test "preflight steps are individual review" {
  write_list tool
  write_info "$(cask_json tool 1.0.0 2.0.0 homebrew/cask "$sha256_ok" null '[{"preflight_steps":[{"steps":[]}]}]')"
  write_outdated "$(outdated_json tool 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'インストール前後の処理' <<<"$output"
}

@test "launchctl uninstall is individual review" {
  write_list docker-desktop
  write_info "$(cask_json docker-desktop 4.0.0 4.1.0 homebrew/cask "$sha256_ok" null '[{"uninstall":[{"launchctl":["com.docker.helper"]}]}]')"
  write_outdated "$(outdated_json docker-desktop 4.0.0 4.1.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'launchctl' <<<"$output"
}

@test "third-party tap is individual review" {
  write_list vendor-app
  write_info "$(cask_json vendor-app 1.0.0 2.0.0 vendor/tap)"
  write_outdated "$(outdated_json vendor-app 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'サードパーティ tap' <<<"$output"
}

@test "missing sha256 is individual review" {
  write_list chromeclone
  write_info "$(cask_json chromeclone 1.0.0 2.0.0 homebrew/cask no_check)"
  write_outdated "$(outdated_json chromeclone 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F 'SHA-256 がない' <<<"$output"
}

@test "auto_updates true is reported as app self-update" {
  write_list firefox
  write_info "$(cask_json firefox 161.0 162.0 homebrew/cask "$sha256_ok" true)"
  write_outdated "$(outdated_json firefox 161.0 162.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'firefox\t161.0\t162.0\t自動更新\t' <<<"$output"
}

@test "deprecated cask shows recorded replacement" {
  write_list old-app
  write_info "$(cask_json old-app 1.0.0 1.0.0 homebrew/cask "$sha256_ok" null '[{"app":["Old.app"]}]' '{}' 'https://example.invalid/old.dmg' true false '"new-app"')"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '非推奨または無効' <<<"$output"
  grep -F '後継: new-app' <<<"$output"
}

@test "disabled cask is flagged" {
  write_list gone
  write_info "$(cask_json gone 1.0.0 1.0.0 homebrew/cask "$sha256_ok" null '[{"app":["Gone.app"]}]' '{}' 'https://example.invalid/gone.dmg' false true)"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '非推奨または無効' <<<"$output"
  grep -F 'disabled' <<<"$output"
}

@test "codex is user-timed even when outdated" {
  write_list codex
  write_info "$(cask_json codex 0.1.0 0.2.0)"
  write_outdated "$(outdated_json codex 0.1.0 0.2.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'codex\t0.1.0\t0.2.0\t利用者判断\t' <<<"$output"
}

@test "claude-code is user-timed even when outdated" {
  write_list claude-code
  write_info "$(cask_json claude-code 2.0.0 2.1.0)"
  write_outdated "$(outdated_json claude-code 2.0.0 2.1.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'claude-code\t2.0.0\t2.1.0\t利用者判断\t' <<<"$output"
}

@test "official outdated cask is a manual confirmation candidate" {
  write_list ripgrep-app
  write_info "$(cask_json ripgrep-app 1.0.0 2.0.0)"
  write_outdated "$(outdated_json ripgrep-app 1.0.0 2.0.0)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'ripgrep-app\t1.0.0\t2.0.0\t手動確認候補\t' <<<"$output"
  grep -F '手動確認' <<<"$output"
  ! grep -F '一括更新' <<<"$output"
}

@test "current official cask is reported as 最新" {
  write_list ripgrep-app
  write_info "$(cask_json ripgrep-app 2.0.0 2.0.0)"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'ripgrep-app\t2.0.0\t2.0.0\t最新\t' <<<"$output"
}

@test "info version mismatch missing from outdated is 要確認" {
  write_list kitty
  write_info "$(cask_json kitty 0.40.0 0.51.1 | jq -c '.outdated = true')"
  printf '%s\n' '{"formulae":[],"casks":[]}' >"$STUB_DIR/outdated.stdout"
  run_classify
  [ "$status" -eq 0 ]
  grep -F $'kitty\t0.40.0\t0.51.1\t要確認\t' <<<"$output"
  grep -F 'brew outdated に出ないが導入版と候補版が異なる' <<<"$output"
  ! grep -F $'\t最新\t' <<<"$output"
}

@test "outdated row without versions is 要確認" {
  write_list app
  write_info "$(cask_json app 1.0.0 2.0.0)"
  write_outdated '{"name":"app"}'
  run_classify
  [ "$status" -eq 0 ]
  grep -F '要確認' <<<"$output"
  ! grep -F '手動確認候補' <<<"$output"
}

@test "7z url with empty depends_on is individual review" {
  write_list font-sarasa-gothic
  write_info "$(cask_json font-sarasa-gothic 1.0.0 1.0.1 homebrew/cask "$sha256_ok" null '[{"font":["Sarasa.ttc"]}]' '{}' 'https://example.invalid/Sarasa.7z')"
  write_outdated "$(outdated_json font-sarasa-gothic 1.0.0 1.0.1)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F '展開用の依存が不明' <<<"$output"
}

@test "7z url with query string is individual review" {
  write_list font-sarasa-gothic
  write_info "$(cask_json font-sarasa-gothic 1.0.0 1.0.1 homebrew/cask "$sha256_ok" null '[{"font":["Sarasa.ttc"]}]' '{}' 'https://example.invalid/Sarasa.7z?dl=1')"
  write_outdated "$(outdated_json font-sarasa-gothic 1.0.0 1.0.1)"
  run_classify
  [ "$status" -eq 0 ]
  grep -F '個別確認' <<<"$output"
  grep -F '展開用の依存が不明' <<<"$output"
}
