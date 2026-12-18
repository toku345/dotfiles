#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  runner="$BATS_TEST_DIRNAME/../../.agents/skills/homebrew-update/scripts/formula_update.py"
  python=$(python3 -I -c 'import sys; print(sys.executable)')
  export FIXTURE_PYTHON="$python"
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
        if [[ ! -e "$PREFIX/no_cleanup_setting" ]]; then
            printf '%s\n' 'HOMEBREW_NO_INSTALL_CLEANUP: set'
        fi
        if [[ "$FIXTURE_SYSTEM" == Darwin* ]]; then
            printf 'macOS: %s\n' "${FIXTURE_MACOS:-26.2}-arm64"
        fi
        ;;
    list)
        if [[ -e "$PREFIX/updated" ]]; then
            printf '%s' '{"formulae":[{"name":"mise","versions":["2026.12.4","2026.12.5"],"optlinked_version":"2026.12.5"}'
        else
            printf '%s' '{"formulae":[{"name":"mise","versions":["2026.12.4"],"optlinked_version":"2026.12.4"}'
        fi
        if [[ -e "$PREFIX/updated" && -e "$PREFIX/dependency" ]]; then
            printf '%s' ',{"name":"libxv","versions":["1.0.13"],"optlinked_version":"1.0.13"}'
        elif [[ -e "$PREFIX/outdated_dependency" ]]; then
            printf '%s' ',{"name":"libxv","versions":["1.0.12"],"optlinked_version":"1.0.12"}'
        fi
        if [[ -d "$PREFIX/Cellar/pkgconf/2.5.1" ]]; then
            printf '%s' ',{"name":"pkgconf","versions":["2.5.1"],"optlinked_version":"2.5.1"}'
        fi
        printf '%s\n' ']}'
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
            if [[ -e "$PREFIX/drop_cleanup_in_dry_run" ]]; then
                touch "$PREFIX/no_cleanup_setting"
            fi
            if [[ -e "$PREFIX/manifest" ]]; then
                cat <<'LOG'
==> Downloading bottle manifests
✔︎ Bottle Manifest mise (2026.12.5)
LOG
            fi
            if [[ -e "$PREFIX/dependency" ]]; then
                printf '%s\n' '==> Would install 1 dependency:' 'libxv 1.0.13'
            fi
            if [[ -e "$PREFIX/outdated_dependency" ]]; then
                printf '%s\n' '==> Would upgrade 1 dependency:' 'libxv 1.0.12 -> 1.0.13'
            fi
            if [[ -e "$PREFIX/warning" ]]; then
                printf '%s\n' 'Warning: pkgconf would be reinstalled' >&2
            fi
            if [[ -e "$PREFIX/pkgconf_warning" ]]; then
                printf '%s\n' 'Warning: pkgconf would be reinstalled due to macOS version mismatch' >&2
            fi
            cat <<'LOG'
==> Would upgrade 1 requested outdated package
mise 2026.12.4 -> 2026.12.5 (99.2MB)
LOG
            printf '%s\n' 'Warning: `$HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` is set: not checking for outdated' \
              'dependents or dependents with broken linkage!' >&2
        else
            if [[ -n "${FIXTURE_PROCESSES:-}" ]]; then
                exec "$FIXTURE_PYTHON" -I "$PREFIX/upgrade_fixture.py"
            fi
            if [[ -e "$PREFIX/reinstall_pkgconf" ]]; then
                receipt="$PREFIX/Cellar/pkgconf/2.5.1/INSTALL_RECEIPT.json"
                cp "$receipt" "$receipt.replacement"
                mv "$receipt.replacement" "$receipt"
            fi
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
        if [[ -e "$PREFIX/broken" || ($# == 2 && -e "$PREFIX/broken_global") ]]; then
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
  cat > "$PREFIX/upgrade_fixture.py" <<'PY'
import os
from pathlib import Path
import signal
import time

prefix = Path(os.environ["PREFIX"])
mode = os.environ["FIXTURE_PROCESSES"]


def wait_for_release():
    deadline = time.monotonic() + 15
    while not (prefix / "release").exists() and time.monotonic() < deadline:
        time.sleep(0.02)


if mode in {"detached", "group", "signal_detached"}:
    if os.fork() == 0:
        if mode != "group":
            os.setsid()
            (prefix / "descendant_ready").touch()
        else:
            (prefix / "descendant_ready").touch()
            with open(os.devnull, "wb") as sink:
                os.dup2(sink.fileno(), 1)
                os.dup2(sink.fileno(), 2)
        wait_for_release()
        os._exit(0)
    if mode != "signal_detached":
        os._exit(0)


def interrupted(signum, frame):
    (prefix / "forwarded").write_text(signal.Signals(signum).name)
    if mode != "stubborn":
        os._exit(128 + signum)


for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(signum, interrupted)
(prefix / "upgrade_ready").touch()
if mode == "self_signal":
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    os.kill(os.getpid(), signal.SIGTERM)
wait_for_release()
PY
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

mac_fixture() {
  export FIXTURE_SYSTEM='Darwin arm64' FIXTURE_BOTTLE_TAG=arm64_tahoe
}

install_pkgconf() {
  local keg="$PREFIX/Cellar/pkgconf/2.5.1"
  mkdir -p "$keg"
  ln -sfn "$keg" "$PREFIX/opt/pkgconf"
  pkgconf_receipt="$keg/INSTALL_RECEIPT.json"
  printf '{"built_on":{"os_version":"macOS %s"}}\n' "$1" > "$pkgconf_receipt"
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

@test "Apple Silicon applies one official Bottle and checks the target and prefix" {
  mac_fixture
  install_pkgconf 26.0
  make_plan
  [[ "$output" == *'"tag": "arm64_tahoe"'* &&
     "$output" == *'"apply_supported": true'* ]]
  apply_plan
  [ "$status" -eq 0 ]
  [[ "$output" == *'"changed": ["mise"]'* ]]
  expected=$(awk '/^brew upgrade / || /^brew linkage /' "$TRACE")
  [ "$expected" = $'brew upgrade --dry-run --formula mise\nbrew upgrade --dry-run --formula mise\nbrew upgrade --formula mise\nbrew linkage --test mise\nbrew linkage --test' ]
}

@test "Apple Silicon can preview either dependency operation but never applies it" {
  mac_fixture
  make_plan
  touch "$PREFIX/dependency"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"no dependency changes"* ]]
  make_plan
  [[ "$output" == *'"apply_supported": false'* && "$output" == *'"install dependency"'* ]]
  apply_plan
  [ "$status" -eq 1 ]
  rm "$PREFIX/dependency"
  touch "$PREFIX/outdated_dependency"
  make_plan
  [[ "$output" == *'"apply_supported": false'* && "$output" == *'"upgrade dependency"'* ]]
  apply_plan
  [ "$status" -eq 1 ]
  assert_no_upgrade
}

@test "a pkgconf reinstall warning blocks apply even with a matching receipt" {
  mac_fixture
  install_pkgconf 26.0
  make_plan
  touch "$PREFIX/pkgconf_warning"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"pkgconf would be reinstalled due to macOS version mismatch"* ]]
  make_plan
  [[ "$output" == *'"apply_supported": false'* ]]
  assert_no_upgrade
}

@test "macOS and pkgconf receipt changes invalidate approval" {
  mac_fixture
  install_pkgconf 26.0
  make_plan
  export FIXTURE_MACOS=26.3
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Plan changed"* ]]
  export FIXTURE_MACOS=26.2
  install_pkgconf 26.1
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Plan changed"* ]]
  export FIXTURE_MACOS=27.0
  make_plan
  [[ "$output" == *'"apply_supported": false'* && "$output" == *"different macOS major version"* ]]
  rm "$pkgconf_receipt"
  make_plan
  [[ "$output" == *'"apply_supported": false'* && "$output" == *"pkgconf state unverified"* ]]
  assert_no_upgrade
}

@test "same-version pkgconf reinstall is detected even after a partial upgrade" {
  mac_fixture
  install_pkgconf 26.0
  make_plan
  touch "$PREFIX/reinstall_pkgconf" "$PREFIX/partial"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *'"upgrade_exit": 12'* && "$output" == *'"changed": ["mise", "pkgconf"]'* &&
     "$output" == *"differ from the approved plan"* ]]
  grep -Fxq 'brew linkage --test mise pkgconf' "$TRACE"
  grep -Fxq 'brew linkage --test' "$TRACE"
}

@test "Homebrew version drift and Intel macOS keep apply disabled" {
  mac_fixture
  make_plan
  export FIXTURE_BREW='Homebrew 7.0.21'
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Only plan is supported here"* ]]
  make_plan
  [[ "$output" == *'"tag": "arm64_tahoe"'* && "$output" == *'"apply_supported": false'* ]]
  export FIXTURE_SYSTEM='Darwin x86_64' FIXTURE_BREW='Homebrew 7.0.20' FIXTURE_BOTTLE_TAG=tahoe
  make_plan
  [[ "$output" == *'"apply_supported": false'* ]]
  assert_no_upgrade
}

@test "schema 1 requires a new plan and approval" {
  mac_fixture
  make_plan
  plan_sha=$("$python" -I -c '
import hashlib, json, pathlib, sys
path = pathlib.Path(sys.argv[1])
plan = json.loads(path.read_bytes())
plan["schema"] = 1
data = json.dumps(plan).encode()
path.write_bytes(data)
print(hashlib.sha256(data).hexdigest())
' "$plan_file")
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported plan format"* ]]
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

@test "cleanup suppression must be effective before the initial dry-run" {
  touch "$PREFIX/no_cleanup_setting"
  run "$python" -I "$runner" plan mise
  [ "$status" -eq 1 ]
  [[ "$output" == *"Required Homebrew settings are not effective"* ]]
  run -1 grep -Fq 'brew upgrade' "$TRACE"
}

@test "cleanup suppression is checked again after the approval dry-run" {
  make_plan
  touch "$PREFIX/drop_cleanup_in_dry_run"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"HOMEBREW_NO_INSTALL_CLEANUP is not effective"* ]]
  [ "$(grep -Fxc 'brew upgrade --dry-run --formula mise' "$TRACE")" -eq 2 ]
  assert_no_upgrade
}

@test "a successful upgrade still fails when only global linkage is broken" {
  make_plan
  touch "$PREFIX/broken_global"
  apply_plan
  [ "$status" -eq 1 ]
  [[ "$output" == *'"upgrade_exit": 0'* && "$output" == *'"errors": ["Linkage failed: all"]'* ]]
  grep -Fxq 'brew linkage --test mise' "$TRACE"
}

check_incomplete_upgrade() {
  make_plan
  FIXTURE_PROCESSES="$1" run "$python" -I - "$runner" "$plan_file" "$plan_sha" "${2:-}" <<'PY'
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

runner, plan, digest, signame = sys.argv[1:]
prefix = Path(os.environ["PREFIX"])
mode = os.environ["FIXTURE_PROCESSES"]
process = subprocess.Popen(
    [sys.executable, "-I", runner, "apply", "--plan", plan, "--sha256", digest],
    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
)
try:
    if signame:
        markers = ["upgrade_ready"]
        if mode == "signal_detached":
            markers.append("descendant_ready")
        deadline = time.monotonic() + 5
        while not all((prefix / marker).exists() for marker in markers):
            assert process.poll() is None and time.monotonic() < deadline
            time.sleep(0.02)
        process.send_signal(signal.Signals[signame])

    stdout, stderr = process.communicate(timeout=9)
    assert process.returncode == 1, (stdout, stderr)
    result = json.loads(stdout)
    assert result["changed"] is None and result["linkage"] == {}, result
    assert "Installed state and linkage unverified" in result["errors"][0], result
    if signame:
        assert (prefix / "forwarded").read_text() == signame
        expected = None if mode == "stubborn" else 128 + signal.Signals[signame]
        assert result["upgrade_exit"] == expected, result
    else:
        expected = -signal.SIGTERM if mode == "self_signal" else 0
        assert result["upgrade_exit"] == expected, result
    if mode in {"detached", "group", "signal_detached"}:
        assert (prefix / "descendant_ready").exists()
    print(result["errors"][0])
finally:
    (prefix / "release").touch()
    if process.poll() is None:
        process.kill()
        process.wait(timeout=2)
PY
  [ "$status" -eq 0 ]
  # The initial plan and the replan each read inventory twice.
  [ "$(grep -c '^brew list ' "$TRACE")" -eq 4 ]
  run -1 grep -q '^brew linkage ' "$TRACE"
}

@test "TERM is forwarded and a detached child prevents any post-interruption verification" {
  check_incomplete_upgrade signal_detached SIGTERM
}

@test "INT forwarding has a deadline even when brew keeps running" {
  check_incomplete_upgrade stubborn SIGINT
}

@test "HUP is forwarded to the dedicated upgrade process group" {
  check_incomplete_upgrade signal SIGHUP
}

@test "an upgrade that exits due to a signal is reported as unverified" {
  check_incomplete_upgrade self_signal
}

@test "a detached child holding output open cannot block reporting indefinitely" {
  check_incomplete_upgrade detached
}

@test "a same-group child that closed output still prevents verification" {
  check_incomplete_upgrade group
}
