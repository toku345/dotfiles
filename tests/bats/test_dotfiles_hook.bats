#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.7.0

setup() {
  root=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  base=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  export HOME="$base/home" XDG_CONFIG_HOME="$base/config" XDG_DATA_HOME="$base/data"
  export XDG_CACHE_HOME="$base/cache" XDG_STATE_HOME="$base/state"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
  unset GIT_INDEX_FILE GIT_TEMPLATE_DIR GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
  src="$base/source repo"
  name=run_after_install-dotfiles-hook.sh
  script="$src/.chezmoiscripts/$name"
  template="$src/dot_git-template/hooks/executable_pre-commit"
  hook="$src/.git/hooks/pre-commit"
  mkdir -p "$HOME" "$src/.chezmoiscripts" "$src/dot_git-template/hooks"
  mkdir -p "$src/dot_local/bin"
  cp "$root/dot_local/bin/executable_scan-staged-secrets" "$src/dot_local/bin/"
  cp "$root/.chezmoiignore" "$src/"
  cp "$root/.chezmoiscripts/$name" "$script"
  cp "$root/dot_git-template/hooks/executable_pre-commit" "$template"
  : > "$base/config.toml"
  git init -q --template= "$src"
  [ ! -e "$hook" ]
}

install_hook() {
  CHEZMOI_SOURCE_DIR="${1:-$src}" sh "$script"
}

apply_fixture() {
  chezmoi --source "$src" --destination "$1" --config "$base/config.toml" \
    --persistent-state "$base/state.db" apply "${@:2}"
}

@test "only a normal home apply installs the executable once" {
  mkdir "$base/isolated"
  apply_fixture "$base/isolated"
  [ ! -e "$hook" ]
  apply_fixture "$HOME" --exclude=scripts
  [ ! -e "$hook" ]
  apply_fixture "$HOME"
  [ -x "$hook" ]
  cmp "$template" "$hook"
  ln "$hook" "$base/original"
  apply_fixture "$HOME"
  [ "$hook" -ef "$base/original" ]
  unlink "$hook"
  apply_fixture "$HOME"
  cmp "$template" "$hook"
}

@test "preserves custom, non-executable and symlink hooks" {
  mkdir -p "$src/.git/hooks"
  echo custom > "$hook"
  chmod +x "$hook"
  run -0 install_hook
  [[ "$output" == *skipping* ]]
  [ "$(cat "$hook")" = custom ]
  cp "$template" "$hook"
  chmod -x "$hook"
  run -0 install_hook
  [[ "$output" == *skipping* ]]
  [ ! -x "$hook" ]
  unlink "$hook"
  ln -s "$base/missing" "$hook"
  install_hook
  [ -L "$hook" ]
  [ ! -e "$base/missing" ]
}

@test "does not follow symlinked hooks directory or source hook" {
  mkdir "$base/other"
  ln -s "$base/other" "$src/.git/hooks"
  install_hook
  [ ! -e "$base/other/pre-commit" ]
  unlink "$src/.git/hooks"
  mv "$template" "$base/template"
  ln -s "$base/template" "$template"
  run -0 install_hook
  [ ! -e "$hook" ]
}

@test "respects hooksPath, configured pre-commit and explicit disable" {
  for key in core.hooksPath hook.custom.event hook.pre-commit.enabled; do
    case "$key" in
      core.*) value="$base/custom" ;;
      *.event) value=pre-commit ;;
      *) value=false ;;
    esac
    git -C "$src" config "$key" "$value"
    GIT_CONFIG=/dev/null run -0 install_hook
    [[ "$output" == *skipping* ]]
    [ ! -e "$hook" ]
    git -C "$src" config --unset "$key"
  done
}

@test "never installs into a parent repository or inherited Git directory" {
  mkdir "$src/nested"
  run -0 install_hook "$src/nested"
  [ ! -e "$hook" ]
  git init -q --template= "$base/other"
  GIT_DIR="$base/other/.git" GIT_WORK_TREE="$base/other" install_hook
  [ -x "$hook" ]
  [ ! -e "$base/other/.git/hooks/pre-commit" ]
}

@test "gitfiles are out of scope and stale worktrees do not affect the clone" {
  git -C "$src" worktree add -q --orphan -b linked "$base/linked"
  git init -q --template= --separate-git-dir="$base/external.git" "$base/separate"
  for checkout in "$base/linked" "$base/separate"; do
    cp -R "$src/dot_git-template" "$checkout/"
    install_hook "$checkout"
  done
  [ ! -e "$base/external.git/hooks/pre-commit" ]
  [ ! -e "$hook" ]
  mv "$base/linked" "$base/away"
  install_hook
  [ -x "$hook" ]
}

@test "unreadable hook settings warn and allow subsequent scripts" {
  git -C "$src" config hook.pre-commit.enabled invalid
  printf '#!/bin/sh\ntouch "%s/finished"\n' "$HOME" > "$src/.chezmoiscripts/run_after_zzz.sh"
  run -0 apply_fixture "$HOME"
  [[ "$output" == *"cannot read Git config"* ]]
  [ -e "$HOME/finished" ]
  [ ! -e "$hook" ]
}

@test "new repositories and dotfiles pick up scanner updates without replacing hooks" {
  apply_fixture "$HOME"
  git init -q --template="$HOME/.git-template" "$base/new"
  cmp "$hook" "$base/new/.git/hooks/pre-commit"
  scanner="$HOME/.local/bin/scan-staged-secrets"
  [ -x "$scanner" ]
  unlink "$scanner"
  run -0 git -C "$src" hook run pre-commit
  [[ "$output" == *"skipping local secret scan"* ]]
  for code in 1 42; do
    printf '#!/bin/sh\nexit %s\n' "$code" > "$scanner"
    chmod +x "$scanner"
    for repo in "$src" "$base/new"; do
      run "-$code" "$repo/.git/hooks/pre-commit"
    done
  done
}

@test "real gitleaks only rejects staged findings" {
  command -v gitleaks >/dev/null || skip 'real gitleaks unavailable'
  cp "$root/.gitleaks.toml" "$src/"
  apply_fixture "$HOME"
  printf 'ordinary text\n' > "$src/example"
  git -C "$src" add example
  printf 'test_token=gh%s%s\n' p "$(printf %s abcdef123456{1..3} | cut -c1-36)" > "$src/example"
  run -0 git -C "$src" hook run pre-commit
  if [[ "$output" == *"Install Gitleaks 8.20.0 or later"* ]]; then
    skip "real gitleaks requires 8.20.0 or later"
  fi
  [[ "$output" != *"skipping local secret scan"* ]]
  git -C "$src" add example
  run -1 git -C "$src" hook run pre-commit
  [[ "$output" == *"leaks found"* ]]
}
