#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

if (( BASH_VERSINFO[0] < 5 )); then
  printf 'Bash 5 or later is required.\n' >&2
  exit 1
fi

if (( $# )); then
  printf 'Usage: %s\n' "${0##*/}" >&2
  exit 1
fi

for dependency in brew jq; do
  if ! command -v "$dependency" >/dev/null; then
    printf '%s is required.\n' "$dependency" >&2
    exit 1
  fi
done

script_dir=$(dirname -- "${BASH_SOURCE[0]}")
snapshot=$(mktemp -d)
trap 'rm -rf -- "$snapshot"' EXIT

collect() {
  local output="$1" status=0
  shift
  HOMEBREW_NO_AUTO_UPDATE=1 brew "$@" >"$output" 2>"$snapshot/stderr" || status=$?
  if (( status )) || [[ -s "$snapshot/stderr" ]]; then
    printf 'brew %s: inventory unavailable (exit %s).\n' "$*" "$status" >&2
    cat "$snapshot/stderr" >&2
    return 1
  fi
}

collect "$snapshot/list" list --cask -1
collect "$snapshot/info" info --cask --installed --json=v2
collect "$snapshot/outdated" outdated --cask --json=v2

jq -ne --rawfile names "$snapshot/list" --slurpfile info "$snapshot/info" \
  --slurpfile outdated "$snapshot/outdated" -f "$script_dir/cask-inventory.jq"
