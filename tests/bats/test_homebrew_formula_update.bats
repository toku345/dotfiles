#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  runner="$BATS_TEST_DIRNAME/../../.agents/skills/homebrew-update/scripts/formula_update.py"
  python=$(python3 -I -c 'import sys; print(sys.executable)')
  export PREFIX="$BATS_TEST_TMPDIR/prefix" TRACE="$BATS_TEST_TMPDIR/trace"
  export HOME="$BATS_TEST_TMPDIR/home" TMPDIR="$BATS_TEST_TMPDIR"
  export FIXTURE_SYSTEM='Linux aarch64' FIXTURE_BREW='Homebrew 7.0.20'
  export FIXTURE_BOTTLE_TAG=arm64_linux
  unset HOMEBREW_NO_VERIFY_ATTESTATIONS HOMEBREW_NO_ASK
  mkdir -p "$PREFIX"/{bin,Cellar,opt} "$HOME"
  export PATH="$PREFIX/bin:$PATH"
  cat > "$PREFIX/bin/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "$FIXTURE_SYSTEM"
EOF
  cat > "$PREFIX/bin/gh" <<'EOF'
#!/bin/sh
[ "$*" = 'auth status --hostname github.com' ] || exit 93
printf '%s\n' 'auth' >> "$TRACE"
if [ -e "$PREFIX/deny" ]; then
    printf '%s\n' 'socket: operation not permitted; credential text' >&2
    exit 1
fi
EOF
  cat > "$PREFIX/bin/brew" <<'EOF'
#!/bin/bash
set -eu
printf 'brew %s\n' "$*" >> "$TRACE"
checksum=$(printf '%064d' 0)
case "$1" in
    --version) echo "$FIXTURE_BREW" ;;
    --prefix) echo "$PREFIX" ;;
    --cellar) echo "$PREFIX/Cellar" ;;
    config)
        printf '%s\n' 'HOMEBREW_NO_AUTO_UPDATE: set' \
          'HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK: set' 'HOMEBREW_VERIFY_ATTESTATIONS: set'
        ;;
    list)
        if [[ -e "$PREFIX/updated" ]]; then
            printf '%s' '{"formulae":[{"name":"mise","versions":["2026.12.4","2026.12.5"],"optlinked_version":"2026.12.5"}'
            if [[ -e "$PREFIX/dependency" ]]; then
                printf '%s' ',{"name":"libxv","versions":["1.0.13"],"optlinked_version":"1.0.13"}'
            fi
            printf '%s\n' ']}'
        else
            printf '%s\n' '{"formulae":[{"name":"mise","versions":["2026.12.4"],"optlinked_version":"2026.12.4"}]}'
        fi
        ;;
    info)
        name=${!#}
        version=1.0.13
        [[ "$name" == mise ]] && version=2026.12.5
        printf '{"formulae":[{"name":"%s","full_name":"%s","tap":"homebrew/core","pinned":false,"revision":0,"versions":{"stable":"%s"},"bottle":{"stable":{"files":{"%s":{"url":"https://ghcr.io/v2/homebrew/core/%s/blobs/sha256:%s","sha256":"%s","cellar":":any"}}}}}]}\n' "$name" "$name" "$version" "$FIXTURE_BOTTLE_TAG" "$name" "$checksum" "$checksum"
        ;;
    --cache)
        name=${!#}
        version=1.0.13
        [[ "$name" == mise ]] && version=2026.12.5
        if [[ -e "$PREFIX/source" ]]; then
            printf '%s/downloads/%s-%s.tar.gz\n' "$PREFIX" "$name" "$version"
        else
            printf '%s/downloads/%s--%s.%s.bottle.tar.gz\n' "$PREFIX" "$name" "$version" "${FIXTURE_CACHE_TAG:-$FIXTURE_BOTTLE_TAG}"
        fi
        ;;
    upgrade)
        [[ "$HOMEBREW_NO_INSTALL_CLEANUP" == 1 ]] || exit 93
        if [[ "$2" == --dry-run ]]; then
            if [[ -e "$PREFIX/manifest" ]]; then
                cat <<'LOG'
==> Downloading bottle manifests
✔︎ Bottle Manifest mise (2026.12.5)
LOG
            fi
            if [[ -e "$PREFIX/dependency" ]]; then
                printf '%s\n' '==> Would install 1 dependency:' 'libxv 1.0.13'
            fi
            if [[ -e "$PREFIX/warning" ]]; then
                printf '%s\n' 'Warning: pkgconf would be reinstalled' >&2
            fi
            cat <<'LOG'
==> Would upgrade 1 requested outdated package
mise 2026.12.4 -> 2026.12.5 (99.2MB)
LOG
            printf '%s\n' 'Warning: `$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` is set: not checking for outdated' \
              'dependents or dependents with broken linkage!' >&2
        else
            mkdir -p "$PREFIX/Cellar/mise/2026.12.5"
            printf '%s\n' '{"poured_from_bottle":true,"source":{"tap":"homebrew/core"}}' > "$PREFIX/Cellar/mise/2026.12.5/INSTALL_RECEIPT.json"
            ln -s "$PREFIX/Cellar/mise/2026.12.5" "$PREFIX/opt/mise"
            if [[ -e "$PREFIX/dependency" ]]; then
                mkdir -p "$PREFIX/Cellar/libxv/1.0.13"
                cp "$PREFIX/Cellar/mise/2026.12.5/INSTALL_RECEIPT.json" \
                   "$PREFIX/Cellar/libxv/1.0.13/INSTALL_RECEIPT.json"
                ln -s "$PREFIX/Cellar/libxv/1.0.13" "$PREFIX/opt/libxv"
            fi
            touch "$PREFIX/updated"
            [[ ! -e "$PREFIX/partial" ]] || exit 12
        fi
        ;;
    linkage)
        [[ "$HOMEBREW_DEVELOPER" == 1 ]] || exit 93
        if [[ -e "$PREFIX/broken" ]]; then
            printf '%s\n' 'Broken dependencies:' '  missing.so'
            exit 1
        fi
        if [[ -e "$PREFIX/advisory" ]]; then
            printf '%s\n' 'Undeclared dependencies with linkage:' '  pcre2'
            exit 1
        fi
        ;;
    *) exit 93 ;;
esac
EOF
  chmod +x "$PREFIX/bin/"*
}

make_plan() {
  run "$python" -I "$runner" plan mise
  [ "$status" -eq 0 ]
  plan_file=$("$python" -I -c 'import json, sys; print(json.load(sys.stdin)["plan"])' <<< "$output")
  plan_sha=$("$python" -I -c 'import json, sys; print(json.load(sys.stdin)["sha256"])' <<< "$output")
}

apply_plan() {
  run "$python" -I "$runner" apply --plan "$plan_file" --sha256 "$plan_sha"
}

assert_no_upgrade() {
  run -1 grep -Fxq 'brew upgrade --formula mise' "$TRACE"
}

@test "plan checks auth first and apply tolerates only the known manifest display difference" {
  touch "$PREFIX/manifest"
  make_plan
  assert_no_upgrade
  expected=$(awk '/^auth$/ || /^brew upgrade /' "$TRACE")
  [ "$expected" = $'auth\nbrew upgrade --dry-run --formula mise' ]
  rm "$PREFIX/manifest"
  apply_plan
  [ "$status" -eq 0 ]
  [ "$(grep -Fxc 'brew upgrade --formula mise' "$TRACE")" -eq 1 ]
  grep -Fxq 'brew linkage --test mise' "$TRACE"
  grep -Fxq 'brew linkage --test' "$TRACE"
}

@test "valid digest is required and a new dependency invalidates the approved plan" {
  make_plan
  run "$python" -I "$runner" apply --plan "$plan_file" --sha256 "$(printf '%064d' 0)"
  [ "$status" -eq 1 ]
  [[ "$output" == *"SHA-256 does not match"* ]]
  touch "$PREFIX/dependency"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Plan changed"* ]]
  assert_no_upgrade
}

@test "an approved newly installed dependency is read back and checked with the target" {
  touch "$PREFIX/dependency"
  make_plan
  apply_plan
  [ "$status" -eq 0 ]
  [[ "$output" == *'"changed": ["libxv", "mise"]'* ]]
  grep -Fxq 'brew linkage --test libxv mise' "$TRACE"
}

@test "auth and unknown warnings prevent an upgrade without disclosing auth diagnostics" {
  make_plan
  touch "$PREFIX/deny"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"network or access denied"* && "$output" != *"credential text"* ]]
  rm "$PREFIX/deny"
  touch "$PREFIX/warning"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported dry-run output"* ]]
  assert_no_upgrade
}

@test "a source cache path blocks before dry-run" {
  touch "$PREFIX/source"
  run "$python" -I "$runner" plan mise
  [ "$status" -eq 1 ]
  [[ "$output" == *"No selected Bottle"* ]]
  run -1 grep -Fq 'brew upgrade' "$TRACE"
}

@test "macOS selects its Bottle from metadata and can plan but cannot apply" {
  export FIXTURE_SYSTEM='Darwin arm64' FIXTURE_BREW='Homebrew 7.0.21'
  export FIXTURE_BOTTLE_TAG=arm64_tahoe
  make_plan
  [[ "$output" == *'"tag": "arm64_tahoe"'* &&
     "$output" == *'"brew_version": "Homebrew 7.0.21"'* &&
     "$output" == *'"apply_supported": false'* ]]
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Only plan is supported here"* ]]
  assert_no_upgrade
  touch "$PREFIX/warning"
  run "$python" -I "$runner" plan mise
  [ "$status" -eq 1 ]
  [[ "$output" == *"pkgconf would be reinstalled"* ]]
  assert_no_upgrade
}

@test "a cache Bottle tag absent from metadata blocks before dry-run" {
  export FIXTURE_SYSTEM='Darwin arm64' FIXTURE_BOTTLE_TAG=arm64_tahoe
  export FIXTURE_CACHE_TAG=arm64_sequoia
  run "$python" -I "$runner" plan mise
  [ "$status" -eq 1 ]
  [[ "$output" == *"Selected Bottle tag is absent from Core metadata"* ]]
  run -1 grep -Fq 'brew upgrade' "$TRACE"
}

@test "a partial update still gets both linkage checks and reports a failure" {
  make_plan
  touch "$PREFIX/partial" "$PREFIX/broken"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *'"upgrade_exit": 12'* && "$output" == *'Linkage failed: all'* ]]
  grep -Fxq 'brew linkage --test mise' "$TRACE"
  grep -Fxq 'brew linkage --test' "$TRACE"
}

@test "known undeclared linkage alone is advisory" {
  make_plan
  touch "$PREFIX/advisory"
  apply_plan
  [ "$status" -eq 0 ]
  [[ "$output" == *'"undeclared_only": true'* ]]
}
