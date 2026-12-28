#!/usr/bin/env bats
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

setup() {
  root=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  base=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  export HOME="$base/home" XDG_CONFIG_HOME="$base/config" XDG_DATA_HOME="$base/data"
  export XDG_CACHE_HOME="$base/cache" XDG_STATE_HOME="$base/state"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
  unset GIT_INDEX_FILE GIT_TEMPLATE_DIR GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
  src="$base/source repo"
  name=run_after_install-dotfiles-hook.py
  script="$src/.chezmoiscripts/$name"
  template="$src/dot_git-template/hooks/executable_pre-commit"
  hook="$src/.git/hooks/pre-commit"
  mkdir -p "$HOME" "$src/.chezmoiscripts" "$src/dot_git-template/hooks"
  cp "$root/.chezmoiignore" "$src/"
  cp "$root/.chezmoiscripts/$name" "$script"
  cp "$root/dot_git-template/hooks/executable_pre-commit" "$template"
  : > "$base/config.toml"
  git init -q --template= "$src"
  [ ! -e "$hook" ]
}

install_hook() {
  CHEZMOI_SOURCE_DIR="${1:-$src}" /usr/bin/python3 -I "$script"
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
  run -1 install_hook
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
    run -0 install_hook
    [[ "$output" == *skipping* ]]
    [ ! -e "$hook" ]
    git -C "$src" config --unset "$key"
  done
}

@test "never installs into a parent repository or inherited Git directory" {
  mkdir "$src/nested"
  run -0 env CHEZMOI_SOURCE_DIR="$src/nested" /usr/bin/python3 -I "$script"
  [ ! -e "$hook" ]
  git init -q --template= "$base/other"
  GIT_DIR="$base/other/.git" GIT_WORK_TREE="$base/other" install_hook
  [ -x "$hook" ]
  [ ! -e "$base/other/.git/hooks/pre-commit" ]
}

@test "linked checkout uses shared hooks and detects another worktree's config" {
  git -C "$src" worktree add -q --orphan -b linked "$base/linked"
  git -C "$src" config extensions.worktreeConfig true
  git -C "$src" config --worktree core.hooksPath /dev/null
  cp -R "$src/dot_git-template" "$base/linked/"
  run -0 install_hook "$base/linked"
  [[ "$output" == *core.hooksPath* ]]
  [ ! -e "$hook" ]
  git -C "$base/source repo" config --worktree --unset core.hooksPath
  install_hook "$base/linked"
  [ -x "$hook" ]
  cmp "$template" "$hook"
}

@test "real gitleaks only rejects staged findings" {
  command -v gitleaks >/dev/null || skip 'real gitleaks unavailable'
  cp "$root/.gitleaks.toml" "$src/"
  install_hook
  printf 'ordinary text\n' > "$src/example"
  git -C "$src" add example
  printf 'test_token=gh%s%s\n' p "$(printf %s abcdef123456{1..3} | cut -c1-36)" > "$src/example"
  run -0 git -C "$src" hook run pre-commit
  [[ "$output" != *"not on PATH"* ]]
  git -C "$src" add example
  run -1 git -C "$src" hook run pre-commit
  [[ "$output" == *"leaks found"* ]]
}
