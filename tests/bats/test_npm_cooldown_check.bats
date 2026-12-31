#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
  SCRIPT="$REPO_ROOT/.chezmoiscripts/run_after_check-npm-cooldown.sh"
  STUB_DIR="$BATS_TEST_TMPDIR/stubs"
  TEST_BIN="$BATS_TEST_TMPDIR/bin"
  MISE_DATA_DIR="$BATS_TEST_TMPDIR/mise"
  mkdir -p "$STUB_DIR" "$TEST_BIN" "$MISE_DATA_DIR/shims" "$BATS_TEST_TMPDIR/home"
  local tool
  for tool in sh dirname basename pwd mktemp rm cat printf; do
    ln -s "$(type -P "$tool")" "$TEST_BIN/$tool"
  done
  export SCRIPT STUB_DIR TEST_BIN MISE_DATA_DIR
}

write_npm_stub() {
  cat > "$STUB_DIR/npm" <<'STUB'
#!/usr/bin/env sh
case "$1" in
  --version)
    if [ "${NPM_STUB_VERSION_FAIL:-0}" = 1 ]; then
      printf '%s\n' "npm version failed" >&2
      exit 1
    fi
    printf '%s\n' "${NPM_STUB_VERSION:-11.10.0}"
    ;;
  config)
    if [ "$2" != get ]; then
      printf '%s\n' "unsupported npm config invocation: $*" >&2
      exit 2
    fi
    if [ -n "${NPM_STUB_CWD_LOG:-}" ]; then
      pwd >> "$NPM_STUB_CWD_LOG"
    fi
    case "$3" in
      min-release-age)
        printf '%s\n' "${NPM_STUB_MIN_RELEASE_AGE:-7}"
        ;;
      before)
        printf '%s\n' "${NPM_STUB_BEFORE:-null}"
        ;;
      *)
        printf '%s\n' "unsupported npm config key: $3" >&2
        exit 2
        ;;
    esac
    ;;
  *)
    printf '%s\n' "unsupported npm invocation: $*" >&2
    exit 2
    ;;
esac
STUB
  chmod +x "$STUB_DIR/npm"
}

write_node_stub() {
  cat > "$STUB_DIR/node" <<'STUB'
#!/usr/bin/env sh
exit "${NODE_STUB_STATUS:-0}"
STUB
  chmod +x "$STUB_DIR/node"
}

run_gate() {
  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    "$SCRIPT"
}

@test "npm missing passes without requiring other tooling" {
  run --separate-stderr env PATH="$STUB_DIR" "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "npm --version failure blocks apply" {
  write_npm_stub
  export NPM_STUB_VERSION_FAIL=1

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm --version' failed"* ]]
}

write_mise_stub() {
  cat > "$STUB_DIR/mise" <<'STUB'
#!/usr/bin/env sh
if [ "$1" = "ls" ] && [ "$2" = "--missing" ] && [ "$3" = "--json" ] && [ "$4" = "node" ]; then
  if [ "${MISE_STUB_NODE_MISSING:-0}" = 1 ]; then
    printf '%s\n' '[{"version":"26.15.1","installed":false}]'
  else
    printf '%s\n' '[{"version":"26.15.1","installed":true}]'
  fi
  exit 0
fi
printf '%s\n' "unsupported mise invocation: $*" >&2
exit 2
STUB
  chmod +x "$STUB_DIR/mise"
}

write_mise_npm_shim() {
  cat > "$MISE_DATA_DIR/shims/npm" <<'STUB'
#!/usr/bin/env sh
printf '%s\n' "mise ERROR Tool not installed for shim: npm" >&2
printf '%s\n' "Missing tool version: core:node@26.15.1" >&2
printf '%s\n' "Install all missing tools with: mise install" >&2
exit 1
STUB
  chmod +x "$MISE_DATA_DIR/shims/npm"
}

run_shim_gate() {
  run --separate-stderr env \
    PATH="$MISE_DATA_DIR/shims:$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    "$SCRIPT"
}

@test "missing pinned node defers npm cooldown check instead of failing apply" {
  write_mise_npm_shim
  write_mise_stub
  export MISE_STUB_NODE_MISSING=1

  run_shim_gate
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"mise install"* ]]
}

@test "mise shim npm --version failure still blocks when node is not missing" {
  write_mise_npm_shim
  write_mise_stub
  export MISE_STUB_NODE_MISSING=0

  run_shim_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm --version' failed"* ]]
}

@test "mise shim npm --version failure still blocks when mise is unavailable" {
  write_mise_npm_shim

  run_shim_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm --version' failed"* ]]
}

@test "tmpdir npm config failure defers when global mise node is missing" {
  cat > "$MISE_DATA_DIR/shims/npm" <<'STUB'
#!/usr/bin/env sh
case "$1" in
  --version)
    printf '%s\n' "11.10.0"
    ;;
  config)
    printf '%s\n' "mise ERROR Tool not installed for shim: npm" >&2
    printf '%s\n' "Missing tool version: core:node@26.15.1" >&2
    exit 1
    ;;
esac
STUB
  chmod +x "$MISE_DATA_DIR/shims/npm"
  write_mise_stub
  export MISE_STUB_NODE_MISSING=1

  run_shim_gate
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"mise install"* ]]
}

@test "tmpdir npm config failure still blocks when mise node is not missing" {
  cat > "$MISE_DATA_DIR/shims/npm" <<'STUB'
#!/usr/bin/env sh
case "$1" in
  --version)
    printf '%s\n' "11.10.0"
    ;;
  config)
    printf '%s\n' "npm config failed" >&2
    exit 1
    ;;
esac
STUB
  chmod +x "$MISE_DATA_DIR/shims/npm"
  write_mise_stub
  export MISE_STUB_NODE_MISSING=0

  run_shim_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read effective npm min-release-age"* ]]
}

@test "non-mise npm --version failure still blocks when mise node is missing" {
  write_npm_stub
  write_mise_stub
  export NPM_STUB_VERSION_FAIL=1
  export MISE_STUB_NODE_MISSING=1

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm --version' failed"* ]]
}

@test "missing node with shims on disk still passes when mise is not on PATH" {
  write_mise_npm_shim

  run --separate-stderr env \
    PATH="$TEST_BIN" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "mise shim reached through .. or a symlink is still deferred" {
  write_mise_npm_shim
  write_mise_stub
  export MISE_STUB_NODE_MISSING=1
  mkdir -p "$BATS_TEST_TMPDIR/via-dotdot"
  ln -s "$MISE_DATA_DIR/shims" "$BATS_TEST_TMPDIR/shims-link"

  run --separate-stderr env \
    PATH="$BATS_TEST_TMPDIR/via-dotdot/../mise/shims:$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"mise install"* ]]

  run --separate-stderr env \
    PATH="$BATS_TEST_TMPDIR/shims-link:$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"mise install"* ]]
}

@test "XDG_DATA_HOME shims are recognized when MISE_DATA_DIR is unset" {
  local xdg_data="$BATS_TEST_TMPDIR/xdg-data"
  mkdir -p "$xdg_data/mise/shims"
  cat > "$xdg_data/mise/shims/npm" <<'STUB'
#!/usr/bin/env sh
printf '%s\n' "mise ERROR Tool not installed for shim: npm" >&2
printf '%s\n' "Missing tool version: core:node@26.15.1" >&2
exit 1
STUB
  chmod +x "$xdg_data/mise/shims/npm"
  write_mise_stub
  export MISE_STUB_NODE_MISSING=1

  run --separate-stderr env -u MISE_DATA_DIR \
    PATH="$xdg_data/mise/shims:$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    XDG_DATA_HOME="$xdg_data" \
    "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"mise install"* ]]
}

@test "npm shim on disk is checked even when the current shell PATH lacks shims" {
  write_npm_stub
  write_mise_stub
  cp "$STUB_DIR/npm" "$MISE_DATA_DIR/shims/npm"
  rm -f "$STUB_DIR/npm"
  export NPM_STUB_VERSION=10.9.0
  export NPM_STUB_MIN_RELEASE_AGE=7
  export NPM_STUB_BEFORE=null

  run --separate-stderr env \
    PATH="$STUB_DIR:$TEST_BIN" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    HOME="$BATS_TEST_TMPDIR/home" \
    MISE_DATA_DIR="$MISE_DATA_DIR" \
    NPM_STUB_VERSION="$NPM_STUB_VERSION" \
    NPM_STUB_MIN_RELEASE_AGE="$NPM_STUB_MIN_RELEASE_AGE" \
    NPM_STUB_BEFORE="$NPM_STUB_BEFORE" \
    "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm cooldown not enforced"* ]]
}

@test "unparseable npm version blocks apply" {
  write_npm_stub
  export NPM_STUB_VERSION=not-a-version

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot parse npm version"* ]]
}

@test "npm versions below 11.10.0 block apply" {
  write_npm_stub

  export NPM_STUB_VERSION=10.9.0
  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm cooldown not enforced"* ]]

  export NPM_STUB_VERSION=11.9.9
  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm cooldown not enforced"* ]]
}

@test "npm 11.10.0 and newer pass when min-release-age is effective" {
  write_npm_stub

  for version in 11.10.0 11.10.1 12.0.0; do
    export NPM_STUB_VERSION="$version"
    export NPM_STUB_MIN_RELEASE_AGE=7
    export NPM_STUB_BEFORE=null
    run_gate
    [ "$status" -eq 0 ]
  done
}

@test "effective min-release-age override blocks apply" {
  write_npm_stub
  export NPM_STUB_MIN_RELEASE_AGE=0
  export NPM_STUB_BEFORE=null

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm cooldown not effective"* ]]
  [[ "$stderr" == *"min-release-age=0"* ]]
}

@test "effective before window is validated" {
  write_npm_stub
  write_node_stub
  export NPM_STUB_MIN_RELEASE_AGE=null
  export NPM_STUB_BEFORE="2026-05-26T00:00:00.000Z"

  export NODE_STUB_STATUS=0
  run_gate
  [ "$status" -eq 0 ]

  export NODE_STUB_STATUS=1
  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"before=2026-05-26T00:00:00.000Z"* ]]
}

@test "effective config is checked from an empty temporary directory" {
  write_npm_stub
  local project_dir="$BATS_TEST_TMPDIR/project"
  local cwd_log="$BATS_TEST_TMPDIR/npm-cwd.log"
  mkdir -p "$project_dir"
  printf '%s\n' "min-release-age=0" > "$project_dir/.npmrc"

  export NPM_STUB_CWD_LOG="$cwd_log"
  export NPM_STUB_MIN_RELEASE_AGE=7
  export NPM_STUB_BEFORE=null

  run --separate-stderr env \
    PATH="$STUB_DIR:/usr/bin:/bin" \
    TMPDIR="$BATS_TEST_TMPDIR" \
    NPM_STUB_CWD_LOG="$NPM_STUB_CWD_LOG" \
    NPM_STUB_MIN_RELEASE_AGE="$NPM_STUB_MIN_RELEASE_AGE" \
    NPM_STUB_BEFORE="$NPM_STUB_BEFORE" \
    sh -c 'cd "$1" && exec "$2"' sh "$project_dir" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -s "$cwd_log" ]
  while IFS= read -r cwd; do
    [[ "$cwd" == "$BATS_TEST_TMPDIR"/npm-cooldown-check.* ]]
  done < "$cwd_log"
}
