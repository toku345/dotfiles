#!/usr/bin/env bats
# shellcheck shell=bash
# Static checks for the shared project-scope update skills and their docs.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd -P "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  SKILL="$REPO_ROOT/.agents/skills/tool-update/SKILL.md"
  export REPO_ROOT SKILL
}

# Print the YAML frontmatter of file $1 (the lines between the first two `---`
# lines). Fail if line 1 is not `---` or the closing `---` is missing.
frontmatter() {
  awk 'NR == 1 { if ($0 != "---") exit 1; next }
       $0 == "---" { closed = 1; exit }
       { print }
       END { if (!closed) exit 1 }' "$1"
}

# Print every repo path the skill cites in backticks, one per line.
cited_paths() {
  # shellcheck disable=SC2016 # the backticks are literal Markdown, not a command substitution
  grep -oE '`(docs|tests|private_dot_config|\.claude)/[^` ]+`|`AGENTS\.md`' "$SKILL" | tr -d '`' | sort -u
}

@test "both update skills have valid name and description frontmatter" {
  local name
  for name in tool-update homebrew-update; do
    run frontmatter "$REPO_ROOT/.agents/skills/$name/SKILL.md"
    [ "$status" -eq 0 ]
    grep -Fqx "name: $name" <<<"$output"
    grep -Eq '^description: .+' <<<"$output"
    if [ "$name" = tool-update ] && grep -Fqx '# tool-update' <<<"$output"; then
      echo "frontmatter output for $name includes the skill body" >&2
      return 1
    fi
  done
}

@test "frontmatter check rejects a skill whose closing delimiter is missing" {
  local broken="$BATS_TEST_TMPDIR/SKILL.md"
  printf '%s\n' '---' 'name: tool-update' 'description: x' '' '# tool-update' > "$broken"
  run frontmatter "$broken"
  [ "$status" -eq 1 ]
}

@test "every repo path the tool-update skill cites exists" {
  run cited_paths
  [ "$status" -eq 0 ]
  local path count=0
  while IFS= read -r path; do
    count=$((count + 1))
    [ -e "$REPO_ROOT/$path" ] || { echo "cited path does not exist: $path" >&2; return 1; }
  done <<<"$output"
  # The skill must keep pointing at the procedure and the policy test.
  (( count >= 3 ))
  grep -Fqx 'docs/mise.md' <<<"$output"
  grep -Fqx 'docs/security.md' <<<"$output"
  grep -Fqx 'tests/bats/test_mise_policy.bats' <<<"$output"
}

@test "the doc sections the tool-update skill names still exist" {
  grep -Fqx '## 更新 (lock の bump)' "$REPO_ROOT/docs/mise.md"
  grep -Fqx '### When to bypass the cooldown' "$REPO_ROOT/docs/security.md"
  grep -Fqx '### Chezmoi Operations' "$REPO_ROOT/AGENTS.md"
  grep -Fq '更新 (lock の bump)' "$SKILL"
  grep -Fq 'When to bypass the cooldown' "$SKILL"
}

@test "Claude Code entries resolve to the same checkout's canonical update skills" {
  local name entry
  for name in tool-update homebrew-update; do
    entry="$REPO_ROOT/.claude/skills/$name"
    [ -L "$entry" ]
    [ "$(readlink "$entry")" = "../../.agents/skills/$name" ]
    [ "$(cd -P "$entry" && pwd -P)" = "$REPO_ROOT/.agents/skills/$name" ]
  done
}

@test "the Homebrew skill links to its runbook from either entry" {
  local link='../../../docs/homebrew-update.md' entry directory
  for entry in .agents .claude; do
    directory="$REPO_ROOT/$entry/skills/homebrew-update"
    grep -Fq "]($link)" "$directory/SKILL.md"
    [ "$directory/$link" -ef "$REPO_ROOT/docs/homebrew-update.md" ]
  done
}

@test "both runbooks link to the canonical update skills" {
  grep -Fq '../.agents/skills/tool-update/SKILL.md' "$REPO_ROOT/docs/mise.md"
  grep -Fq '../.agents/skills/homebrew-update/SKILL.md' "$REPO_ROOT/docs/homebrew-update.md"
}
