#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  ROOT="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
  SOURCE="$ROOT/source"
  DEST="$ROOT/home"
  BREW_DIR="$DEST/.homebrew"
  POLICY="$REPO_ROOT/private_dot_homebrew/private_brew.env"
  mkdir "$SOURCE" "$DEST"
  cp "$REPO_ROOT/.chezmoiignore" "$SOURCE/"
  cp -R "$REPO_ROOT/private_dot_homebrew" "$SOURCE/"
  : >"$ROOT/config.toml"
  umask 002
}

isolated_chezmoi() {
  env -i HOME="$DEST" PATH="$PATH" LC_ALL=C \
    chezmoi --no-tty --source "$SOURCE" --destination "$DEST" \
    --config "$ROOT/config.toml" --persistent-state "$DEST/state.boltdb" "$@"
}

apply_homebrew() {
  isolated_chezmoi apply --exclude=scripts "$BREW_DIR"
}

mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

assert_private_policy() {
  [ "$(mode "$BREW_DIR")" = 700 ]
  [ "$(mode "$BREW_DIR/brew.env")" = 600 ]
  cmp "$POLICY" "$BREW_DIR/brew.env"
  run isolated_chezmoi diff --exclude=scripts "$BREW_DIR"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# Keep the original state database so chezmoi can detect a subsequent manual chmod.
apply_previous_policy() {
  local old_dir="$ROOT/previous/dot_homebrew"
  mkdir -p "$old_dir"
  cp "$POLICY" "$old_dir/brew.env"
  SOURCE="$ROOT/previous" apply_homebrew
  [ "$(mode "$BREW_DIR")" = 775 ]
  [ "$(mode "$BREW_DIR/brew.env")" = 664 ]
}

@test "Homebrew policy is private on fresh installs regardless of umask" {
  local mask
  for mask in 002 022 077; do
    umask "$mask"
    DEST="$ROOT/home-$mask"
    BREW_DIR="$DEST/.homebrew"
    mkdir "$DEST"
    apply_homebrew
    assert_private_policy
  done
}

@test "Homebrew migration preserves trust data and stays private on reapply" {
  apply_previous_policy
  printf '{}\n' >"$BREW_DIR/trust.json"
  : >"$BREW_DIR/trust.json.lock"
  chmod 600 "$BREW_DIR/trust.json" "$BREW_DIR/trust.json.lock"

  apply_homebrew
  assert_private_policy
  apply_homebrew
  assert_private_policy
  cmp "$BREW_DIR/trust.json" - <<<'{}'
  [ ! -s "$BREW_DIR/trust.json.lock" ]
  [ "$(mode "$BREW_DIR/trust.json")" = 600 ]
  [ "$(mode "$BREW_DIR/trust.json.lock")" = 600 ]
}

@test "Homebrew migration asks before overwriting a manual chmod" {
  apply_previous_policy
  chmod go-w "$BREW_DIR"
  run apply_homebrew <<<"overwrite"
  [ "$status" -eq 0 ]
  [[ "$output" == *".homebrew"*"overwrite"* ]]
  assert_private_policy
}

@test "Homebrew migration corrects existing permissions without prior chezmoi state" {
  mkdir "$BREW_DIR"
  cp "$POLICY" "$BREW_DIR/brew.env"
  chmod 664 "$BREW_DIR/brew.env"
  apply_homebrew
  assert_private_policy
}
