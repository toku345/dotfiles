#!/usr/bin/env bats

bats_require_minimum_version 1.5.0
load test_helper_bash5

setup() {
  script="$BATS_TEST_DIRNAME/../../scripts/homebrew/cask-inventory.sh"
  resolve_bash5
  export INVENTORY_FIXTURE="$BATS_TEST_TMPDIR"
  mkdir "$INVENTORY_FIXTURE/bin"
  export PATH="$INVENTORY_FIXTURE/bin:$PATH"
  cat > "$INVENTORY_FIXTURE/bin/brew" <<'STUB'
#!/bin/sh
test "$HOMEBREW_NO_AUTO_UPDATE" = 1 || exit 95
printf '%s\n' "$*" >> "$INVENTORY_FIXTURE/calls"
case "$*" in
  'list --cask -1') input=list ;;
  'info --cask --installed --json=v2') input=info ;;
  'outdated --cask --json=v2') input=outdated ;;
  *) exit 96 ;;
esac
cat "$INVENTORY_FIXTURE/$input"
if [ -f "$INVENTORY_FIXTURE/$input.stderr" ]; then
  cat "$INVENTORY_FIXTURE/$input.stderr" >&2
fi
if [ -f "$INVENTORY_FIXTURE/$input.fail" ]; then
  exit 23
fi
STUB
  chmod +x "$INVENTORY_FIXTURE/bin/brew"
}

fixture() {
  printf '%s\n' "$@" > "$INVENTORY_FIXTURE/list"
  jq -Rn '[inputs | select(length > 0) | {
    token: ., installed: "1", version: "2", tap: "homebrew/cask",
    sha256: ("a" * 64), auto_updates: null, pinned: false, deprecated: false,
    disabled: false, artifacts: [{app: ["Example.app"]}]
  }] | {casks: .}' < "$INVENTORY_FIXTURE/list" > "$INVENTORY_FIXTURE/info"
  jq '{casks: [.casks[] | {name: .token, installed_versions: [.installed],
      current_version: .version, pinned}]}' "$INVENTORY_FIXTURE/info" > "$INVENTORY_FIXTURE/outdated"
}

change_fixture() {
  local file=$1
  jq "$2" "$INVENTORY_FIXTURE/$file" > "$INVENTORY_FIXTURE/changed"
  mv "$INVENTORY_FIXTURE/changed" "$INVENTORY_FIXTURE/$file"
}

@test "reports Cask dispositions using only the three inventory queries" {
  fixture sarasa codex codexbar claude-code claude-code@latest own-updates retired pinned third-party no-sha latest unlisted
  change_fixture info '
    (.casks[] | select(.token == "own-updates") | .auto_updates) = true |
    (.casks[] | select(.token == "retired")) += {deprecated: true, deprecation_replacement_cask: "successor"} |
    (.casks[] | select(.token == "pinned") | .pinned) = true |
    (.casks[] | select(.token == "third-party") | .tap) = "vendor/tap" |
    (.casks[] | select(.token == "no-sha") | .sha256) = "no_check" |
    (.casks[] | select(.token == "latest") | .version) = "latest" |
    (.casks[] | select(.token == "sarasa") | .depends_on) = {}
  '
  change_fixture outdated '
    .casks |= map(select(.name != "unlisted")) |
    (.casks[] | select(.name == "pinned") | .pinned) = true |
    (.casks[] | select(.name == "latest") | .current_version) = "latest"
  '
  run --separate-stderr "$BASH5_BIN" "$script"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  jq -e '
    INDEX(.casks[]; .token) |
    .sarasa.status == "manual_check_candidate" and .sarasa.installed_version == "1"
    and .sarasa.candidate_version == "2"
    and .sarasa.reasons == ["dependencies_and_old_version_unchecked"]
    and .codex.status == "manual_timing" and .codexbar.status == "manual_check_candidate"
    and ."claude-code".status == "manual_timing" and ."claude-code@latest".status == "manual_timing"
    and ."own-updates".status == "app_managed"
    and .retired.status == "deprecated_or_disabled" and .retired.replacements == ["successor"]
    and .pinned.reasons == ["pinned"] and ."third-party".reasons == ["third_party_tap"]
    and ."no-sha".reasons == ["sha256_unavailable"] and .latest.reasons == ["unfixed_version"]
    and .unlisted.status == "not_reported" and .unlisted.candidate_version == null
  ' <<< "$output"
  [ "$(cat "$INVENTORY_FIXTURE/calls")" = 'list --cask -1
info --cask --installed --json=v2
outdated --cask --json=v2' ]
}

@test "candidate artifact warnings are evidence for individual review" {
  fixture installer service flight uninstall zap missing
  change_fixture info '
    (.casks[] | select(.token == "installer") | .artifacts) = [{pkg: ["Example.pkg"]}, {installer: [{script: "setup"}]}] |
    (.casks[] | select(.token == "service") | .artifacts) = [{service: ["example"]}] |
    (.casks[] | select(.token == "flight") | .artifacts) = [{preflight: null}, {uninstall_postflight_steps: []}] |
    (.casks[] | select(.token == "uninstall") | .artifacts) = [{uninstall: [{script: "cleanup", launchctl: "example"}]}] |
    (.casks[] | select(.token == "zap") | .artifacts) = [{zap: [{launchctl: "example"}]}] |
    (.casks[] | select(.token == "missing")) |= del(.artifacts)
  '
  run "$BASH5_BIN" "$script"
  [ "$status" -eq 0 ]
  jq -e '
    INDEX(.casks[]; .token) |
    .installer.reasons == ["installer", "pkg"] and .service.reasons == ["service"]
    and .flight.reasons == ["preflight", "uninstall_postflight_steps"]
    and .uninstall.reasons == ["uninstall_launchctl", "uninstall_script"]
    and .zap.status == "manual_check_candidate"
    and .missing.reasons == ["artifact_metadata_unavailable"]
  ' <<< "$output"
}

@test "preserves mismatched names and rejects ambiguous or invalid metadata" {
  fixture old-name current-name duplicated drift missing bad-auto no-tap info-only
  sed '/^info-only$/d' "$INVENTORY_FIXTURE/list" > "$INVENTORY_FIXTURE/changed"
  mv "$INVENTORY_FIXTURE/changed" "$INVENTORY_FIXTURE/list"
  change_fixture info '
    .casks |= (map(select(.token != "old-name" and .token != "missing")) +
      map(select(.token == "duplicated"))) |
    (.casks[] | select(.token == "current-name") | .old_tokens) = ["old-name"] |
    (.casks[] | select(.token == "bad-auto") | .auto_updates) = "false" |
    (.casks[] | select(.token == "no-tap") | .tap) = ""
  '
  change_fixture outdated '
    .casks |= (map(select(.name != "old-name" and .name != "missing" and .name != "info-only")) +
      [{name: "outdated-only"}]) |
    (.casks[] | select(.name == "drift") | .current_version) = "3"
  '
  run "$BASH5_BIN" "$script"
  [ "$status" -eq 0 ]
  jq -e '
    INDEX(.casks[]; .token) |
    ."old-name".possible_current_token == "current-name" and ."old-name".status == "needs_review"
    and ."current-name".status == "manual_check_candidate"
    and all(.duplicated, .missing, ."info-only", ."outdated-only"; .reasons == ["inventory_mismatch"])
    and .drift.reasons == ["outdated_metadata_mismatch"]
    and all(."bad-auto", ."no-tap"; .reasons == ["metadata_unavailable"])
  ' <<< "$output"
}

@test "an empty successful inventory returns a JSON object" {
  fixture
  run "$BASH5_BIN" "$script"
  [ "$status" -eq 0 ]
  jq -e '.casks == []' <<< "$output"
}

@test "a failed query or a warning produces diagnostics without an inventory" {
  fixture example
  touch "$INVENTORY_FIXTURE/info.fail"
  run --separate-stderr "$BASH5_BIN" "$script"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *'brew info --cask --installed --json=v2: inventory unavailable (exit 23).'* ]]
  rm "$INVENTORY_FIXTURE/info.fail"

  printf 'Warning: incomplete query\n' > "$INVENTORY_FIXTURE/outdated.stderr"
  run --separate-stderr "$BASH5_BIN" "$script"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *'Warning: incomplete query'* ]]
}

@test "invalid and incompatible JSON produce no inventory" {
  fixture example
  printf '%s\n' '{}' > "$INVENTORY_FIXTURE/info"
  run --separate-stderr "$BASH5_BIN" "$script"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *'brew info: unexpected Cask JSON'* ]]

  fixture example
  printf '%s\n' '{"casks":[' > "$INVENTORY_FIXTURE/outdated"
  run --separate-stderr "$BASH5_BIN" "$script"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *'outdated'* ]]
}
