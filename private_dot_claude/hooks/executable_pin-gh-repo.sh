#!/usr/bin/env bash
# shellcheck shell=bash
# SessionStart hook: pin the GitHub repository that gh-here may read.
#
# gh-here is allow-listed and runs outside the sandbox, so the repository must
# not come from anything the session can change later. This hook runs before the
# session's first command, resolves `origin` of the project directory once, and
# records it under ~/.local/state, which sandboxed commands cannot write and
# permissions.deny closes to the file tools. The environment carries only the
# session id, never the repository. When no repository can be resolved there is
# no record, and gh-here refuses to run. A resumed session keeps what its start
# recorded: by then the session could have changed .git.
#
# Must exit 0: a problem here only disables gh-here, not the session.
# See docs/adr/0002-claude-code-sandbox-gh-investigation.md "Follow-up 2026-12-22".
set -uo pipefail

# Fixed on purpose: gh-here must not be redirected by XDG_STATE_HOME.
readonly RECORD_DIR="$HOME/.local/state/gh-here/sessions"

warn() {
  printf 'pin-gh-repo: %s\n' "$1" >&2
}

# Print OWNER/REPO for a github.com origin URL; fail on anything else.
parse_repo() {
  local url="$1" repo
  local LC_ALL=C

  case "$url" in
    git@github.com:*) repo="${url#git@github.com:}" ;;
    ssh://git@github.com/*) repo="${url#ssh://git@github.com/}" ;;
    https://github.com/*) repo="${url#https://github.com/}" ;;
    *) return 1 ;;
  esac
  repo="${repo%.git}"
  [[ "$repo" =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || return 1
  case "${repo#*/}" in
    . | ..) return 1 ;;
  esac
  printf '%s\n' "$repo"
}

# Read the stored value itself: no GIT_* overrides, no includes, no insteadOf.
# Several origin URLs give several lines, which parse_repo rejects.
resolve_repo() {
  local name url

  # An empty path would make git -C fall back to the working directory.
  [[ "$1" == /* ]] || return 1
  for name in ${!GIT_@}; do
    unset "$name"
  done
  url="$(git -C "$1" config --local --no-includes --get-all remote.origin.url 2>/dev/null)" || return 1
  parse_repo "$url"
}

main() {
  local input session_id="" repo record
  local start_pattern='"source"[[:space:]]*:[[:space:]]*"(startup|clear)"'
  local id_pattern='"session_id"[[:space:]]*:[[:space:]]*"([0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})"'

  if [[ -z "${CLAUDE_ENV_FILE:-}" ]]; then
    warn "CLAUDE_ENV_FILE is not set; gh-here stays disabled"
    return 0
  fi

  input="$(cat)"
  if [[ "$input" =~ $id_pattern ]]; then
    session_id="${BASH_REMATCH[1]}"
  else
    warn "no session id in the hook input; gh-here stays disabled"
  fi

  # Always export, so that a value inherited from elsewhere never survives.
  printf 'export GH_HERE_SESSION=%s\n' "$session_id" >> "$CLAUDE_ENV_FILE" ||
    warn "cannot write CLAUDE_ENV_FILE; gh-here stays disabled"
  [[ -n "$session_id" ]] || return 0

  record="$RECORD_DIR/$session_id"
  if [[ ! "$input" =~ $start_pattern ]]; then
    # Keep a record that is still in use from being pruned.
    [[ ! -f "$record" ]] || touch "$record" || warn "cannot refresh the record: $record"
    return 0
  fi

  if ! rm -f "$record"; then
    warn "cannot remove the previous record: $record"
    return 0
  fi

  repo="$(resolve_repo "${CLAUDE_PROJECT_DIR:-}")" || return 0

  if ! (umask 077 && mkdir -p "$RECORD_DIR" && printf '%s\n' "$repo" > "$record"); then
    warn "cannot write the record: $record"
    rm -f "$record"
    return 0
  fi

  find "$RECORD_DIR" -type f -mtime +30 -delete || warn "cannot prune old records"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main
  exit 0
fi
