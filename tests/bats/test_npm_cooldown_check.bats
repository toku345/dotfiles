#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
  SCRIPT="$REPO_ROOT/dot_local/bin/executable_check-npm-cooldown"
  export MISE_TOOL_INSTALL_PATH="$BATS_TEST_TMPDIR/node install"
  STUB_DIR="$MISE_TOOL_INSTALL_PATH/bin"
  mkdir -p "$STUB_DIR"
  export SCRIPT STUB_DIR
  write_node_stub
}

write_npm_stub() {
  cat > "$STUB_DIR/npm" <<'STUB'
#!/usr/bin/env sh
if [ -n "${NPM_STUB_CALL_LOG:-}" ]; then
  echo "$*" >> "$NPM_STUB_CALL_LOG"
fi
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
    "$SCRIPT"
}

@test "a missing bundled npm fails even with another npm on PATH" {
  local fallback="$BATS_TEST_TMPDIR/fallback"
  mkdir -p "$fallback"
  STUB_DIR="$fallback" write_npm_stub
  run --separate-stderr env PATH="$fallback:/usr/bin:/bin" "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"missing executable: $STUB_DIR/npm"* ]]
}

@test "a directory at bin/npm fails without running another npm on PATH" {
  local fallback="$BATS_TEST_TMPDIR/fallback"
  mkdir "$fallback" "$STUB_DIR/npm"
  STUB_DIR="$fallback" write_npm_stub
  export NPM_STUB_CALL_LOG="$BATS_TEST_TMPDIR/calls"
  run --separate-stderr env PATH="$fallback:/usr/bin:/bin" "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"missing executable: $STUB_DIR/npm"* ]]
  [ ! -e "$NPM_STUB_CALL_LOG" ]
}

@test "a directory at bin/node fails even with another node on PATH" {
  local fallback="$BATS_TEST_TMPDIR/fallback"
  mkdir "$fallback"
  mv "$STUB_DIR/node" "$fallback/node"
  mkdir "$STUB_DIR/node"
  write_npm_stub
  run --separate-stderr env PATH="$fallback:/usr/bin:/bin" "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"missing executable: $STUB_DIR/node"* ]]
}

@test "a bundled npm symlink to an executable file passes" {
  write_npm_stub
  mv "$STUB_DIR/npm" "$STUB_DIR/npm-cli.js"
  ln -s npm-cli.js "$STUB_DIR/npm"
  run_gate
  [ "$status" -eq 0 ]
}

@test "Node postinstall checks the selected npm on install, update and retry" {
  local config="$REPO_ROOT/private_dot_config/mise/config.toml"
  local hook home="$BATS_TEST_TMPDIR/home with spaces"
  [ ! -e "$REPO_ROOT/.chezmoiscripts/run_after_check-npm-cooldown.sh" ]
  hook=$(python3 - "$config" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as config:
    hook = tomllib.load(config)["tools"]["node"]["postinstall"]
if hook["when"] != "always":
    sys.exit("Node postinstall must run on every install")
print(hook["run"])
PY
  )
  [ -n "$hook" ]
  mkdir -p "$home/.local/bin"
  cp "$SCRIPT" "$home/.local/bin/check-npm-cooldown"
  write_npm_stub
  run env HOME="$home" sh -c "$hook"
  [ "$status" -eq 0 ]

  export MISE_TOOL_INSTALL_PATH="$BATS_TEST_TMPDIR/new"
  printf '#!/bin/sh\nexit 2\n' > "$STUB_DIR/npm"
  export PATH="$STUB_DIR:$PATH"
  STUB_DIR="$MISE_TOOL_INSTALL_PATH/bin"
  mkdir -p "$STUB_DIR"
  write_node_stub
  write_npm_stub
  run env HOME="$home" NPM_STUB_MIN_RELEASE_AGE=0 sh -c "$hook"
  [ "$status" -eq 1 ]
  [[ "$output" == *"npm cooldown not effective"* ]]
  run env HOME="$home" sh -c "$hook"
  [ "$status" -eq 0 ]
}

@test "npm --version failure blocks install" {
  write_npm_stub
  export NPM_STUB_VERSION_FAIL=1

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm --version' failed"* ]]
}

@test "unparseable npm version blocks install" {
  write_npm_stub
  export NPM_STUB_VERSION=not-a-version

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot parse npm version"* ]]
}

@test "npm versions below 11.10.0 block install" {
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

@test "effective min-release-age override blocks install" {
  write_npm_stub
  export NPM_STUB_MIN_RELEASE_AGE=0
  export NPM_STUB_BEFORE=null

  run_gate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"npm cooldown not effective"* ]]
  grep -Eq '(^|[[:space:]])min-release-age=0[[:space:]]*$' <<< "$stderr"
}

@test "effective before window is validated" {
  write_npm_stub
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
