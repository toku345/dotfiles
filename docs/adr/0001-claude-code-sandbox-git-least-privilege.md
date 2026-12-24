# ADR 0001: Claude Code Sandbox — Git Least Privilege Model

## Status

Accepted

**Amendment 2026-08-26**: `permissions.deny` の Read/Edit rule と sandbox の関係を、公式 docs ([Configure permissions](https://code.claude.com/docs/en/permissions)) に基づき二層に分けて記録する。**tool-permission 層**: Read/Edit deny rule は Claude の built-in file tool と Claude Code が認識する Bash file command (`cat` / `head` / `tail` / `sed`) に適用され、sandbox の有無と独立に効く。ただし自前でファイルを open する Python / Node script のような任意の subprocess には適用されない (docs: "They don't apply to arbitrary subprocesses that read or write files indirectly"). **OS-level 層**: sandbox 有効時に限り、deny rule は `sandbox.filesystem` 設定と merge されて最終的な sandbox boundary を成す (docs: "Filesystem restrictions in the sandbox combine the `sandbox.filesystem` settings with Read and Edit deny rules; both are merged into the final sandbox boundary")。したがって `dangerouslyDisableSandbox` が外すのは OS-level 層のみで、tool-permission 層は残る — 「deny は bypass しても外れない」という要約は前者を無視するため使わない。この二層モデルの帰結として、上記 "Empirical baseline coverage snapshot" で Anthropic baseline 非カバーと確認済みの `~/.config/gcloud/**` と `~/.terraform.d/**` については user-side `permissions.deny` が唯一の tool-permission 層になる。credential Read deny 10 件は `tests/codex/verify_claude_update_policy.py` の `validate_permission_gates` が required-subset として CI で pin する。

**Amendment 2026-10-27**: `sandbox.excludedCommands` は Bash permission rule と同じ照合方式で、wildcard がなければ完全一致になる ([Sandboxing](https://code.claude.com/docs/en/sandboxing): "`docker` matches only `docker` with no arguments. `docker *` matches `docker` with or without arguments")。従来の `["docker", "gh", "codex"]` は引数付きの呼び出しに効いていなかった (2.1.310 で確認。それ以前の版での照合方式は未確認) ため、3件とも削除して `[]` にする。`gh *` は採用せず、限定した閲覧系例外も適用範囲の検証がないため追加しない。経緯と実機結果は [ADR 0002](0002-claude-code-sandbox-gh-investigation.md#re-investigation-2026-10-27)。下記 Decision の JSON 例、Negative の `allowAllUnixSockets` 受け入れ理由 (2)、Known Limitations の Mach service の項をこれに合わせて改訂した。

## Context

Claude Code's sandbox (`~/.claude/settings.json`) historically listed `excludedCommands: ["git", "gh"]`. Those bare entries were intended as exclusions; under the matching verified on 2.1.310 they do not match calls with arguments. This ADR addresses removing `git` from `excludedCommands`. `gh` is covered separately in [ADR 0002](0002-claude-code-sandbox-gh-investigation.md).

**Scope**: This ADR covers the global user settings (`~/.claude/settings.json`), which apply to all repositories. Per-project `.claude/settings.json` overrides are not used.

`git` was excluded as a pragmatic workaround for two issues:

1. **SSH access**: `git push` via SSH requires reading `~/.ssh/known_hosts` and `~/.ssh/config`, plus access to the SSH agent Unix socket (`$SSH_AUTH_SOCK`), all of which the default sandbox denies.
2. **Git hooks**: Tools like Lefthook and Husky execute as git child processes. Their stash operations write to `/tmp`, which the default sandbox write allowlist (`allowOnly: ["."]`) blocks.

A matching `excludedCommands` entry runs commands outside the OS filesystem/network sandbox while retaining ordinary permission checks. The former claim that Mach-service restrictions remain enforced was withdrawn (see Known Limitations). Broad exclusions conflict with least privilege, even though the historical bare entries did not match argument-bearing calls under the verified 2.1.310 semantics.

The official Claude Code documentation recommends:

> "This is the recommended approach when a tool needs write access to a specific location, rather than excluding the tool from the sandbox entirely with `excludedCommands`."
>
> — [Claude Code Sandboxing Documentation](https://code.claude.com/docs/en/sandboxing)

### Environment

- macOS (local Claude Code sessions)
- Linux via SSH from macOS (remote Claude Code sessions)
- SSH agent socket paths are dynamic:
  - macOS: `/private/tmp/com.apple.launchd.<random>/Listeners`
  - Linux: `/tmp/ssh-<random>/agent.<PID>`

### Sandbox configuration layers

The sandbox consists of two independently managed layers:

| Layer | Set by | Configured in | Purpose |
|---|---|---|---|
| Default deny rules (`read.denyOnly`, `write.denyWithinAllow`) | Anthropic (Claude Code built-in) | Not visible in any settings file; shown only in session startup sandbox display | Baseline protection — exact scope is opaque (not documented by Anthropic). See "Empirical baseline coverage snapshot" below for the verified breakdown. |
| User allow/exclude rules (`allowRead`, `allowWrite`, `excludedCommands`, etc.) | Repository maintainer | `~/.claude/settings.json` (global user settings; managed via chezmoi in this repo) | User-level sandbox permissions applied to all repositories (this ADR's scope) |

**Important**: The default deny rules use two types of path patterns with different enforcement behavior — see Known Limitations for details.

**Note**: Some files appear in both `sandbox.filesystem.allowRead` and `permissions.deny` (e.g., `~/.ssh/config`, `~/.ssh/known_hosts`). These layers are independent: `permissions.deny` blocks Claude's Read/Edit/Write tool access; `sandbox.filesystem.allowRead` permits child processes (git, ssh) to read at the OS/Seatbelt level. Both entries are required.

### Empirical baseline coverage snapshot

Anthropic's built-in default deny is not documented; exact scope is only inferable from runtime behavior. The baseline operates at two layers, each observable through a different mechanism. Verified 2026-05-19 on Linux Claude Code 2.1.x.

**Sandbox-layer baseline** (`read.denyOnly` / `write.denyWithinAllow`) — observable in the session startup sandbox display ("Filesystem:" entry in the system prompt). Contains absolute paths only:

- `~/.aws/config`, `~/.aws/credentials`
- `~/.ssh/id_rsa{,.pub}`, `~/.ssh/id_ed25519{,.pub}`
- `~/.ssh/config`, `~/.ssh/known_hosts`, `~/.ssh/authorized_keys`
- `~/.netrc`, `~/.npmrc`
- `~/.docker/config.json`, `~/.kube/config`
- `~/.config/gh/hosts.yml`

**Tool-permission-layer baseline** (baseline `permissions.deny` bare-names) — not directly visible in any settings file; observable indirectly via `crw-rw-rw- nobody nogroup 1, 3` ghost char-special entries that appear in `ls -la` output when cwd matches a chezmoi-source-style layout. As of the verification date, the baseline bare-name list consists of shell and tool configuration files:

- `.bashrc`, `.bash_profile`
- `.gitconfig`, `.gitmodules`
- `.idea`, `.mcp.json`

**NOT in either baseline layer** (verified absent — must be enforced via user-side absolute-path `permissions.deny` entries if needed):

- `.env`, `.envrc`
- bare-name `id_ed25519`, `id_rsa` (absolute-path `~/.ssh/id_*` variants ARE covered by the sandbox layer)
- `*.key`, `*.pem`
- bare-name `.netrc`, `.npmrc` (absolute-path `~/.netrc`, `~/.npmrc` ARE covered by the sandbox layer)

See [Issue #212](https://github.com/toku345/dotfiles/issues/212) / [PR #216](https://github.com/toku345/dotfiles/pull/216) for the verification context and the rationale for removing user-side bare-name secret denies that were assumed to overlap this baseline.

## Decision

Remove `git` from `excludedCommands` and grant minimal sandbox permissions. The current baseline excludes only `gh-here`, a read-only wrapper pinned to the session's repository (see [ADR 0002](0002-claude-code-sandbox-gh-investigation.md#follow-up-2026-12-22-one-pinned-repository-outside-the-sandbox)); `gh` itself, `docker`, and `codex` start inside the sandbox, with ordinary permission-controlled retries available as needed.

```json
{
  "sandbox": {
    "filesystem": {
      "allowRead": ["~/.ssh/known_hosts", "~/.ssh/config", "~/.ssh/config.local", "~/.orbstack/ssh/config"],
      "allowWrite": ["/tmp", "~/.ssh/known_hosts"]
    },
    "network": {
      "allowLocalBinding": true,
      "allowAllUnixSockets": true
    },
    "excludedCommands": []
  }
}
```

### Rationale for each permission

| Permission | Why |
|---|---|
| `allowRead: ~/.ssh/known_hosts` | SSH host key verification |
| `allowRead: ~/.ssh/config` | SSH host aliases and identity file selection |
| `allowRead: ~/.ssh/config.local` | SSH config `Include` target; OpenSSH aborts if unreadable |
| `allowRead: ~/.orbstack/ssh/config` | SSH config `Match exec` Include target; required when OrbStack is installed |
| `allowWrite: /tmp` | Lefthook/Husky stash operations and temp files |
| `allowWrite: ~/.ssh/known_hosts` | First SSH connection writes host key; contains only public keys |
| `allowAllUnixSockets: true` | SSH agent access; `allowUnixSockets` requires literal paths but `$SSH_AUTH_SOCK` is dynamic (note: opens ALL Unix sockets, not just SSH agent — see Negative consequences) |

### What is NOT permitted

- Private keys (`~/.ssh/id_ed25519`, `~/.ssh/id_rsa`) — provided via SSH agent
- Arbitrary filesystem writes — only `.` (working directory), `/tmp`, and `~/.ssh/known_hosts`
- Arbitrary network hosts — `allowedDomains` is not explicitly configured; new outbound domains trigger a permission prompt at runtime

## Consequences

### Positive

- **Reduced attack surface for git**: Git operations retain filesystem and network restrictions rather than adopting a blanket `git *` exclusion. Do not infer that the historical bare `git` entry excluded calls with arguments.
- **Aligned with official guidance**: Follows Claude Code's recommended `allowWrite` pattern over `excludedCommands`.

### Negative

- **`allowAllUnixSockets: true` is broader than ideal**: Allows all sandboxed commands (not just `git`) to connect to any Unix socket, including Docker / OrbStack daemons. Compared to a matching blanket `git *` exclusion, filesystem/network constraints remain — but Unix socket access is an additional attack surface, and the historical bare `git` entry does not establish a meaningful exposure comparison. A future `allowUnixSockets` glob/pattern support would allow narrowing to `$SSH_AUTH_SOCK` only. **Accepted because**: (1) prompt injection is one possible misuse path, not a prerequisite for every attack; (2) `docker` is not excluded and reaches its daemon socket from inside the sandbox — the socket access this permission grants is what `docker` needs, while direct reads of `~/.docker/config.json` (registry credentials) remain blocked inside the sandbox; daemon/socket access can grant capabilities beyond that filesystem boundary and is not full isolation; (3) HTTPS migration was evaluated but rejected due to global settings scope — SSH is used across multiple repos and environments; (4) upstream feature request for `allowUnixSockets` glob/env-var support is the long-term fix.
- **`/tmp` write access is global**: All sandboxed commands can write to `/tmp`. `/tmp` is an OS-standard world-writable directory; risk increase is limited.
- **`.` (cwd) includes `.git/`, except protected paths**: The default `allowOnly: ["."]` covers `.git/` within the working directory. `.git/config` is nevertheless write-protected inside the sandbox as of Claude Code 2.1.310 (Linux) / 2.1.316 (macOS), measured 2026-11-02 for [#443](https://github.com/toku345/dotfiles/issues/443) (see Known Limitations). `.git/hooks/` is also write-protected on both versions (`touch .git/hooks/<name>` fails: Linux `Read-only file system`, macOS `Operation not permitted`), so a sandboxed command cannot plant a hook that a later unsandboxed git call would run. On Linux, other `.git/` paths (for example `objects/`, `refs/`, `info/`) remain writable; macOS was not checked for these.

### Risks

| Risk | Likelihood | Mitigation |
|---|---|---|
| First connection to new SSH host auto-adds host key to `known_hosts` | Low | `~/.ssh/known_hosts` is in `allowWrite`; contains only public host keys |
| `allowedDomains` doesn't apply to SSH (port 22) | Low | SSH access is gated by SSH agent and `~/.ssh/config` allowRead; no additional mitigation needed |
| Lefthook needs writes beyond `/tmp` | Low | Add paths to `allowWrite` as discovered |
| New SSH config `Include` target not in `allowRead` | Low | Add to `allowRead`; missing entries cause silent SSH config resolution failure |

### Known Limitations

- **`denyOnly` glob patterns only protect files within cwd** (empirically observed; not documented by Anthropic — behavior may change): Bare glob patterns in the sandbox `denyOnly` read config (e.g., `*.key`, `.env.*`) are resolved relative to cwd by `sandbox-runtime`'s `normalizePathForSandbox()`. As a result, `*.key` only blocks `<cwd>/*.key`, not `~/secret.key` or files in subdirectories. Absolute-path entries (e.g., `~/.docker/config.json`) are enforced regardless of cwd. Verified on macOS 15.7.4 and macOS 26.3.1 with Claude Code 2.1.81.
- **User-side bare-name `permissions.deny` entries cause cwd-relative bind-mount fallout** (empirically observed; documented in [Issue #212](https://github.com/toku345/dotfiles/issues/212) / [PR #216](https://github.com/toku345/dotfiles/pull/216)): Adding bare-name patterns to user `permissions.deny` (e.g., `Read(.env)`, `Read(id_ed25519)`) causes `sandbox-runtime` to bind-mount `/dev/null` at `<cwd>/<bare-name>` whenever a child process is spawned. This surfaces as (1) `chezmoi apply -v` failing with `no such file or directory` errors at the source root, and (2) `git status` listing the bare-name paths as untracked character-special entries (`crw-rw-rw- nobody:nogroup 1, 3`). The Anthropic baseline produces the same fallout for its own bare-name set (see "Empirical baseline coverage snapshot" above for what is/isn't covered), but that is upstream scope ([anthropic-experimental/sandbox-runtime#139](https://github.com/anthropic-experimental/sandbox-runtime/issues/139)). User-side additions must be weighed against this fallout — prefer absolute-path entries (`Read(~/.ssh/id_ed25519)`) over bare-name entries (`Read(id_ed25519)`) whenever possible.
- **~~`excludedCommands` does not bypass Mach service restrictions~~** (withdrawn 2026-10-27): The original observation used bare entries (`gh`), which under the matching verified on 2.1.310 match only the command with no arguments, so the tested `gh <args>` calls were most likely never excluded. With `gh *`, a standalone `gh` call reaches `trustd` and completes TLS ([ADR 0002](0002-claude-code-sandbox-gh-investigation.md#re-investigation-2026-10-27)). The community reports [#28954](https://github.com/anthropics/claude-code/issues/28954) / [#17821](https://github.com/anthropics/claude-code/issues/17821) may share the same cause (unverified). Every part of a compound command must match before exclusion is possible (not sufficient by itself); `gh ... | jq` did not match the tested `gh *` exclusion.
- **`pgrep` / `ps` cannot enumerate processes inside the sandbox** (empirically observed on Darwin 25.4.0 with Claude Code; not documented by Anthropic — behavior may change): macOS process enumeration goes through the `sysmond` Mach service, which the sandbox denies. `pgrep` then prints `sysmon request failed with error: sysmond service not found` followed by `pgrep: Cannot get process list` and exits non-zero with empty stdout. This is a sandboxed Mach-service restriction; listed separately because the failure mode silently skews PID-tree logic (an empty result looks like "no descendants", not an error). Affected paths in this repository:
  - `tests/bats/test_triple_review.bats` T1-7 / T1-8 / T1-10 — guarded with the `skip_if_pgrep_unavailable` helper in `tests/bats/test_helper_triple_review.bash`, which probes pgrep against a short-lived child process so the guard does not misfire when PID 1 transiently has no children (e.g. in minimal containers).
  - `dot_local/bin/executable_triple-review` `collect_descendants` / `kill_children` — works correctly when `triple-review` is invoked directly from a terminal (the supported entry point); running it through Claude Code's Bash tool requires `dangerouslyDisableSandbox: true`.
- **User settings relative paths resolve against `~/.claude/`** (documented in [Sandbox path prefixes](https://code.claude.com/docs/en/settings#sandbox-path-prefixes)): Paths without a prefix (e.g., `foo`) in `~/.claude/settings.json` resolve to `~/.claude/foo`, not `<cwd>/foo`. Use absolute paths or `~/` prefixes for paths outside `~/.claude/`. Project settings (`.claude/settings.json`), if used, resolve relative to the project root. This ADR does not use project-level settings.
- **`git push -u` cannot persist upstream tracking inside the sandbox** (measured 2026-11-02 for [#443](https://github.com/toku345/dotfiles/issues/443) on Claude Code 2.1.310 / Linux and 2.1.316 / macOS; previously listed as resolved because an earlier version allowed the write): sandboxed `git config --local` fails in both a plain repository and a linked worktree — Linux: `could not lock config file .git/config: File exists` (`.git/config.lock` exists only inside the sandbox, as a 0-byte character device); macOS: `could not lock config file .git/config: Operation not permitted`. The push itself can succeed while upstream tracking is not written, so later bare `git push` / `git pull` fail. Set the upstream in an approved unsandboxed call (e.g. `git branch --set-upstream-to=origin/<branch>`). The write protection is kept: a writable `.git/config` lets sandboxed commands set code-executing options such as `core.hooksPath` or `core.fsmonitor`.

### Resolved Limitations

- **SSH config `Include` targets not in `allowRead`** (resolved by adding `~/.ssh/config.local` and `~/.orbstack/ssh/config` to `allowRead`): OpenSSH aborts config resolution if an `Include` target is unreadable, even under `Match exec` conditions. `~/.ssh/config.local` is present in this environment. `~/.orbstack/ssh/config` is included defensively for OrbStack-enabled environments.

### Rollback

Restore a reviewed backup of the exact prior settings only with explicit authorization. The historical suggestion to re-add bare `"git"` is not a functional blanket exclusion under the verified matching rules; do not replace it with `"git *"` as an automatic rollback.
