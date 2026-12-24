# ADR 0002: Claude Code Sandbox — GitHub CLI (`gh`) Cannot Be Sandboxed

## Status

Superseded (2026-10-27). The Decision below rested on the conclusion that `excludedCommands` cannot bypass the `trustd` Mach service restriction. That conclusion most likely came from tests in which the exclusion never matched: `sandbox.excludedCommands` uses the same matching as Bash permission rules (verified on 2.1.310; not re-checked on the older versions the original tests used), the bare entry `gh` matches only `gh` with no arguments, so those `gh <args>` invocations most likely remained sandboxed. With the wildcard entry `gh *`, a standalone `gh` call runs outside the sandbox and TLS to `api.github.com` succeeds without `dangerouslyDisableSandbox`. This is historical probe evidence from [PR #438](https://github.com/toku345/dotfiles/pull/438), not a new probe during integration. The re-investigation is recorded in [Re-investigation 2026-10-27](#re-investigation-2026-10-27), and the current `excludedCommands` list in [Follow-up 2026-12-22](#follow-up-2026-12-22-one-pinned-repository-outside-the-sandbox). The investigation results below remain accurate for `gh` running *inside* the sandbox.

## Context (historical)

`gh` was in `excludedCommands` alongside `git` (see [ADR 0001](0001-claude-code-sandbox-git-least-privilege.md)). ADR 0001 moved `git` to a least-privilege sandbox model. This ADR documents why `gh` cannot follow the same approach and remains in `excludedCommands`.

`gh` (Go-based) requires macOS TLS trust service (`com.apple.trustd.agent`) for HTTPS certificate verification. The sandbox blocks this Mach service.

## Decision (superseded)

`gh` remains in `excludedCommands`. TLS operations additionally require `dangerouslyDisableSandbox: true` per invocation — `excludedCommands` alone does not bypass Seatbelt Mach service restrictions.

Re-attempt sandboxing when either condition is met:

- Claude Code resolves the `enableWeakerNetworkIsolation` wiring issue ([#26466](https://github.com/anthropics/claude-code/issues/26466))
- `gh` or Go adds support for `SSL_CERT_FILE` on macOS

## Investigation Results

### `SSL_CERT_FILE=/etc/ssl/cert.pem`

Go's `crypto/x509` can read certificates from a file specified by `SSL_CERT_FILE`, bypassing `trustd`. However, Go's `crypto/x509` excludes macOS from `SSL_CERT_FILE` support at the platform level, regardless of cgo. On macOS, certificate verification always delegates to Security framework. The workaround was tested and confirmed to fail with the same `x509: OSStatus -26276` error.

### `GODEBUG=x509usefallbackroots=1`

Tested 2026-03-21, gh v2.88.1 / Go 1.26.

This GODEBUG setting is documented to disable the macOS platform verifier and force the pure-Go verifier. However, all three combinations were tested and failed with the same `x509: OSStatus -26276` error (an macOS Security framework error code, not a pure-Go verifier error), indicating the platform verifier is still active despite the GODEBUG setting: `GODEBUG + SSL_CERT_FILE`, `SSL_CERT_FILE` only, `GODEBUG` only. Re-verified 2026-03-23 with identical results.

Re-test when `gh` or Go is updated to a new major version.

Tracked upstream: [#34876](https://github.com/anthropics/claude-code/issues/34876), [#23416](https://github.com/anthropics/claude-code/issues/23416), [#26466](https://github.com/anthropics/claude-code/issues/26466).

### `enableWeakerNetworkIsolation`

`enableWeakerNetworkIsolation` was also configured but had no observable effect due to the wiring issue ([#26466](https://github.com/anthropics/claude-code/issues/26466); `#28954` was closed as duplicate). This setting is documented for use with `httpProxyPort` (MITM proxy). Whether it would grant standalone `trustd` access if the wiring issue were resolved remains unknown. Re-test after the issue is resolved.

### `excludedCommands` does not bypass Mach service restrictions

> Superseded: the tests below used the bare entry `gh`, which under the matching verified on 2.1.310 does not match `gh <args>`. See [Re-investigation 2026-10-27](#re-investigation-2026-10-27).

Testing confirmed that `excludedCommands` does not bypass Seatbelt Mach service restrictions. `gh` in `excludedCommands` still fails with the same TLS error. The only working method is `dangerouslyDisableSandbox: true` on each Bash invocation. `gh` remains in `excludedCommands` to relax filesystem restrictions, but TLS requires per-call sandbox bypass.

## Consequences

> Superseded: see [Re-investigation 2026-10-27](#re-investigation-2026-10-27).

- `gh` remains in `excludedCommands`, relaxing filesystem restrictions but not Mach service restrictions
- TLS-dependent `gh` operations require `dangerouslyDisableSandbox: true` per invocation

## Re-investigation 2026-10-27

Reported and verified in [PR #438](https://github.com/toku345/dotfiles/pull/438) with Claude Code 2.1.310 on macOS. The integration work did not repeat these runtime probes.

### Findings

- **Matching semantics**: `sandbox.excludedCommands` entries are matched like Bash permission rules; without a wildcard the match is exact. The [sandboxing docs](https://code.claude.com/docs/en/sandboxing) state: "`docker` matches only `docker` with no arguments. `docker *` matches `docker` with or without arguments". Empirically, with a bare `ruby` entry excluded, `ruby -e` writing to `$HOME` fails with `EPERM`, i.e. it ran sandboxed. The previous `["docker", "gh", "codex"]` therefore had no effect on any invocation with arguments.
- **Compound commands are not excluded unless every part matches** (a necessary, not sufficient condition; redirects, `cd`, and substitutions may keep a call sandboxed). Under `claude -p --settings '{"sandbox":{"excludedCommands":["gh *"]}}'`, `gh pr list -L 1 --json number` succeeded (including TLS to `api.github.com`), while the same command piped into `jq` ran sandboxed and failed reading `~/.config/gh/hosts.yml`.
- **Behavior inside the sandbox**: `gh` cannot read `~/.config/gh/hosts.yml` and fails at startup; `docker` socket operations (`docker ps`) succeed via `allowAllUnixSockets`, but `~/.docker/config.json` (registry credentials) is unreadable; `codex` cannot write `~/.codex`.
- **Codex plugin**: `codex@openai-codex` launches through `node "${CLAUDE_PLUGIN_ROOT}/scripts/codex-companion.mjs" ...`, so a `codex *` exclusion would not apply to plugin calls.

### Decision

> The empty list is superseded: see [Follow-up 2026-12-22](#follow-up-2026-12-22-one-pinned-repository-outside-the-sandbox). `gh *` stays rejected.

Set `sandbox.excludedCommands` to `[]`: remove the ineffective bare `docker`, `gh`, and `codex` entries without turning them into blanket exclusions.

- Do not adopt `gh *`: it would automatically put writes, extensions, and other arbitrary `gh` invocations outside the filesystem/network sandbox. Prior retries do not establish that every future invocation has equivalent exposure.
- No narrow read-only exclusion is added yet. Even a command-prefix exception needs verified matching, argument/extension behavior, compound-command behavior, and negative tests before deployment; this integration has no such runtime evidence for a safe small set.
- `gh` continues to start sandboxed. When a sandbox-specific failure is established, use the ordinary approval-controlled unsandboxed retry rather than changing command form to evade a block. `--jq` avoids a pipeline but does not itself grant an exclusion in this baseline.
- `docker` needs no blanket exclusion for socket access. Direct credential-file denial remains useful, but Docker daemon/socket reachability is not full isolation and remains a hardening follow-up.
- `codex *` would not cover the plugin's `node` launcher. Direct CLI and plugin calls retain their ordinary retry/permission paths; no broader `node` exclusion is added.

Note (Issue #275): codex-plugin-cc was removed from the managed settings. The plugin-launcher sentences above are the 2026-10-27 record, not a current dependency.

### Accepted trade-offs and boundaries

- Read-only `gh` calls may still require a per-call retry. We accept that friction rather than automatically widening sandbox access. (Refined by [Follow-up 2026-11-02](#follow-up-2026-11-02-443): the retry of an allow-listed read runs without a prompt.)
- Exclusion bypasses OS filesystem/network isolation, not ordinary permission checks. Explicit asks remain; read-only or allow-rule decisions may bypass the classifier, while other commands can reach it. Conversation agreement is separate: commit, push, apply, and shared writes still need explicit agreement within task scope ([permission policy](../agent-permissions.md)).
- The matching findings above are version-specific evidence, not a promise of universal technical enforcement.

### Not adopted

- **`allowUnsandboxedCommands: false`**: some paths may still rely on the unsandboxed retry (e.g. scripts that enumerate processes with `pgrep`). Escape-path and socket hardening remain separately scoped follow-ups, not changes in this integration.

## Follow-up 2026-11-02 (#443)

[Issue #443](https://github.com/toku345/dotfiles/issues/443) reported an approval prompt on every unsandboxed retry of read-only `gh` calls.

### Findings

Measured with headless `claude -p --permission-mode manual --permission-prompts none` (no auto-mode classifier; anything that would prompt is denied automatically) on Claude Code 2.1.310 / Linux (bubblewrap) and 2.1.316 / macOS (Seatbelt), against the live user settings. Both platforms gave the same results:

- The sandboxed attempt of any `gh` call fails reading `~/.config/gh/hosts.yml`.
- When the agent retries with `dangerouslyDisableSandbox: true`, a call matching a `permissions.allow` entry (`gh pr view`, also piped into `jq`) runs without a prompt. A read without an allow entry (`gh pr checks`) needs approval. A write in `permissions.ask` (`gh issue comment`) is denied on the first attempt.
- A narrow `excludedCommands: ["gh pr view *"]` overlay made `gh pr view` succeed on the first attempt and did not affect `gh pr checks`. This was measured with the allow entry present, so it does not show that an exclusion alone removes the prompt.

After adding the new entries (Linux, overlaid with `--settings`), retries of `gh pr checks`, `gh pr status`, `gh repo view`, and `gh run list` ran without a prompt, while `gh run view` and `gh issue comment` were still denied.

The prompts in the Issue most likely came from reads without an allow entry.

### Decision

> Superseded, both the allow entries and the empty exclusion list: see [Follow-up 2026-12-22](#follow-up-2026-12-22-one-pinned-repository-outside-the-sandbox).

Add `gh pr checks`, `gh pr status`, `gh repo view` and `gh run list` to `permissions.allow`. Keep `sandbox.excludedCommands` at `[]`.

- An exclusion would only save the failing first attempt, and would require the exclusion policy and its test to change.
- `gh run view` is not added: `--log` writes a local log cache, and unsandboxed writes need explicit approval under the user-global CLAUDE.md.
- Allowing `hosts.yml` reads inside the sandbox stays rejected: it exposes the token to every sandboxed command.

Accepted trade-off: each allow-listed read still makes one failing sandboxed attempt before the retry.

## Follow-up 2026-11-18: narrow the allow list

### Context

An organization distributed managed settings (server-managed settings) that add `autoMode.hard_deny` rules but no `permissions`. The auto mode docs say actions matching an allow, ask, or deny rule resolve immediately. Inferred, not stated in the docs: an allow match never reaches the classifier, so `hard_deny` does not apply to it. Measured in #443 above: an allow match also runs without a prompt on the unsandboxed retry. An allow entry therefore bypasses both the classifier and the sandbox.

### Decision

Keep in user-global `permissions.allow` only the read-only `gh` entries, which need the unsandboxed retry, plus the existing low-risk entries: `npm list` and the WebFetch domains (tool rules, not Bash commands). This change did not re-check whether `npm list` needs its allow entry. Also remove `Bash(fish -n)`: without a wildcard it matches only a bare `fish -n` call, so it never applied to `fish -n <file>`. Remove 16 entries:

- `npm test`, `yarn test`, `cargo build`, `cargo test`, `cargo check`: run arbitrary commands through repo scripts.
- `git fetch`: `--upload-pack` runs an arbitrary command.
- `chezmoi diff`, `chezmoi status`, `chezmoi cat`: `--source` / `--config` evaluate arbitrary templates, which can run commands through `output`. They can also print decrypted values.
- `jq`: `jq -n env` prints the environment, and `jq` can read any file.
- `tree`: `-o` overwrites a file.
- `git diff`, `git log`, `git show`: `--output=` writes a file, and `git diff --no-index` also reads files outside the repository.
- `git status`, `git blame`: low risk, but they work inside the sandbox and need no allow entry.

`tests/codex/verify_claude_update_policy.py` rejects these entries and their ` *` spellings.

### Consequences

- A compound call such as `gh pr view ... | jq ...` no longer resolves from the allow list on the unsandboxed retry, because every part of a compound call must match. A bare `gh` read still does.
- An unsandboxed run of a removed command now goes through the classifier or a prompt. This includes the unsandboxed `git fetch` that the Claude `/pr-review` gate runs to resolve its base. If the classifier blocks it, the gate aborts (fails closed).
- The same applies to `chezmoi diff`, which the repository's Definition of Done runs outside the sandbox because it needs the chezmoi state database.
- Unverified: whether a removed command that writes or uses the network (such as `git fetch`) still runs without a prompt inside the sandbox in auto mode, and whether a narrow rule such as `Bash(npm test)` stays active in auto mode.
- Re-adding an entry restores the bypass. Handle frequent prompts some other way.

## Follow-up 2026-12-16: read-only wrapper for inline review comments

> The wrapper is superseded by `gh-here pr comments`: see [Follow-up 2026-12-22](#follow-up-2026-12-22-one-pinned-repository-outside-the-sandbox). The conditions for allow-listing a wrapper still hold, except that `gh-here` takes the repository from the session's record and validates a fixed set of options instead of accepting none.

### Context

Inline pull request review comments (comments attached to a line) are not available from `gh pr view`: its `comments` field holds conversation comments and `reviews` holds review bodies. The upstream requests ([cli/cli#359](https://github.com/cli/cli/issues/359), [cli/cli#11477](https://github.com/cli/cli/issues/11477)) are open and not on the roadmap. Reading them needs `gh api`, and `Bash(gh api:*)` is a required `permissions.ask` entry, so every read prompts. Removing that ask entry would also stop prompting for `gh api -X POST` and similar writes, and would let `gh api` bypass the asks on `gh pr comment`, `gh pr merge` and the other listed writes.

### Decision

Keep `Bash(gh api:*)` in `permissions.ask`. Add one allow entry, `Bash(gh-pr-review-comments:*)`, for a wrapper this repository owns (`dot_local/bin/executable_gh-pr-review-comments`).

The wrapper is allow-listed rather than left to the auto-mode classifier so that the read resolves the same way in every permission mode and does not depend on a per-call judgment. The cost is the one recorded on 2026-11-18: an allow match reaches neither the classifier nor managed `hard_deny`, and runs unprompted on the unsandboxed retry. The wrapper therefore has to be safe on its own. A wrapper may be allow-listed only if all of these hold:

- It performs one fixed read. The host (`--hostname github.com`), the HTTP method (`--method GET`), the endpoint shape and the `--jq` filter are constants in the script.
- Its only inputs are values it validates itself: `OWNER/REPO` and a pull request number, each matched against a strict pattern under the C locale, so the bracket ranges stay ASCII-only whatever locale the caller has. It accepts no options and forwards no caller argument to `gh`. The one exception is a sole `-h` / `--help`, which prints usage with shell builtins and never reaches `gh`. The repository is a required argument, so `gh`'s `{owner}` / `{repo}` placeholders, which resolve from `GH_REPO` or the git remotes without that validation, are not used.
- The script body starts no program other than `gh`: usage, errors and validation use shell builtins only. It sets `GH_PAGER=cat` and unsets `GH_FORCE_TTY`, so `gh` does not start a pager.
- Formatting happens inside the wrapper. A caller that pipes the output into another command makes a compound call, which does not match the allow entry.
- Bats tests pin the exact arguments passed to `gh`, the rejected inputs, and the filter (`tests/bats/test_gh_pr_review_comments.bats`).

A wrapper that forwards arguments to `gh api` must not be allow-listed: it would be `gh api` without the ask.

### Trust boundaries and accepted trade-offs

- `--paginate` follows the `Link` header of each response. Only the first URL is built by the wrapper; later pages trust responses from github.com.
- The allow entry matches a command name. The `PATH` lookup, the `gh` binary, its configuration and token (`GH_CONFIG_DIR`, `GH_TOKEN`), and proxy variables are trusted, as they already are for the allow-listed `gh` reads.
- The interpreter's startup is trusted as well: the `bash` that the shebang resolves from `PATH`, a file named by `BASH_ENV`, and exported functions all take effect before or inside the script body, so the caller's environment can run other code. A call that puts a variable assignment in front of the command (`BASH_ENV=… gh-pr-review-comments …`) does not match the allow entry and prompts; an environment that already carries such a variable is not defended against.
- The wrapper reads review comments of any github.com repository the token can read, without a prompt. This is the same exposure as the allow-listed `gh pr view`.
- GitHub Enterprise Server hosts are out of scope because the host is fixed.
- Thread state (resolved, outdated) is only available from GraphQL and is not returned. Reading it still goes through `gh api graphql` and its prompt.
- The verifier checks `permissions.allow` against a forbidden list, not an exact list, so it does not stop a later, looser wrapper from being added. The conditions above are enforced by review.

## Follow-up 2026-12-22: one pinned repository outside the sandbox

### Context

The 2026-11-02 decision accepted one failing sandboxed attempt before every allow-listed `gh` read. In daily use that friction turned out not to be worth it. Claude Code's [sandbox troubleshooting docs](https://code.claude.com/docs/en/sandbox-troubleshooting.md#go-based-clis-fail-tls-verification-on-macos) recommend adding a pattern such as `gh *` to `sandbox.excludedCommands` when `gh` fails TLS verification on macOS, and the [setup docs](https://code.claude.com/docs/en/sandbox-setup.md) advise keeping each pattern as narrow as the program allows.

No pattern of raw `gh` is narrow enough. `gh` takes the repository from `-R` or a URL, so every allow-listed read reaches every repository the token can read, private ones included, without a prompt. Excluding those reads extends this to workflow subagents, which work on content the session did not write. An instruction hidden in such content could then have a private repository read. Narrowing the token instead (a fine-grained personal access token per repository) is not available on every machine this configuration is used on.

### Decision

Allow and exclude exactly one command, `gh-here` (`dot_local/bin/executable_gh-here`), and put all of raw `gh` behind one ask rule, `Bash(gh:*)`.

- **The repository is pinned at session start.** A SessionStart hook (`private_dot_claude/hooks/executable_pin-gh-repo.sh`) resolves `origin` of the project directory and writes it to `~/.local/state/gh-here/sessions/<session id>`. `gh-here` reads only that record. It ignores the working directory and git, because the session can change both. No repository has to be registered by hand.
- **It fails closed.** The environment carries only the session id. If the hook did not run, or the directory has no single github.com `origin`, there is no record and `gh-here` exits with status 3. A value injected through a project's `env` setting is overwritten by the hook, and without the hook it does not name a record.
- **A resumed session keeps its record.** Only `startup` and `clear` resolve the repository. By the time of a resume the session could have changed `.git`.
- **The record is closed on both sides.** Sandboxed commands cannot write `~/.local/state`. The file tools are not sandboxed, so `permissions.deny` has `Edit(~/.local/state/gh-here/**)`.
- **Arguments are an allow list.** `pr view|diff|checks|comments`, `pr list`, `issue view|list` and `run list` accept a number and a few options whose values match a strict pattern. `--repo`, URLs, `--web`, `--jq`, `--template` and `--search` are rejected. `gh-here pr comments N` replaces `gh-pr-review-comments` and keeps its fixed request and filter.
- `tests/codex/verify_claude_update_policy.py` pins the exact exclusion list, the allow, ask and deny entries, and the hook registration, and rejects any raw `gh` pattern in `permissions.allow`.

### Alternatives not adopted

- **Exclude the allow-listed raw `gh` reads**: no first failure either, but every readable repository stays reachable without a prompt, now also from workflow subagents.
- **A hook that inspects each `gh` command**: the reads would still need allow entries, so with hooks disabled only the allow entries remain. Here a missing hook leaves `gh-here` unusable.
- **A hand-maintained map from directory to repository**: every new checkout needs an entry, and private repository names would have to live in a configuration file.
- **Resolve the repository from the working directory on every call**: a session can create a nested repository with any `origin` and change into it.
- **Mask the token** (`sandbox.credentials.files` with `"mode": "mask"`): the [settings reference](https://code.claude.com/docs/en/settings-reference.md#sandbox-credentials-files) says macOS makes the file unreadable instead, and substitution needs the experimental TLS termination.

### Findings

Measured on Claude Code 2.1.354 / macOS with headless `claude -p`, using these settings without the user settings:

- `gh-here` succeeded on the first attempt without a prompt in the main session, in an Agent subagent and in a workflow subagent, and still did after a compaction and after `/clear`. After a resume it kept the first repository although `origin` had changed. Raw `gh pr view` was stopped in all three.
- A call with another session's id (`GH_HERE_SESSION=… gh-here …`, through `env`, or after `export`) does not match the exclusion. It asked for approval in manual mode, and in auto mode it ran inside the sandbox and failed there.
- Sandboxed commands could not write the record, nor move, replace or delete `.git` of the session's checkout, in a main checkout as well as in a linked worktree. They could not create `.git` in the start directory either, both outside git and in a subdirectory of a checkout.
- In auto mode the Write tool could overwrite both the record and the `.git` file of a worktree. With the deny rule, writes to the record were refused from the Write tool, from a Bash redirection, and from the same redirection with `dangerouslyDisableSandbox`, while the hook kept working.

### Accepted trade-offs

- **Raw `gh` always asks**, reads included (`gh search`, `gh run view`, `gh repo view`, `gh auth status`). Headless sessions are refused.
- **Another repository needs its own session.** An `origin` that is a fork does not reach the upstream's pull requests, and an SSH host alias is not resolved. Raw `gh` with its prompt covers these cases.
- **The auto-mode classifier can still be wrong.** It let through an unsandboxed retry of `bash -c 'gh …'`, which no permission pattern for `gh` matches. An unsandboxed retry of `gh-here` with another session's id is the same kind of case, because the ids are readable. An approved write to `.git` can change `origin`, which the next new or cleared session then pins.
- A pipe, `cd`, a redirection or a substitution can keep the call sandboxed, where it fails.
- The hook runs once per session start. Sessions that were open before the hook was deployed have to be started again.
- **Not measured on Linux.** The protection of `.git` and of the record is Claude Code behavior that can change between versions.

## TODO

- [ ] After Claude Code [#26466](https://github.com/anthropics/claude-code/issues/26466) is resolved, re-test `enableWeakerNetworkIsolation`
- [ ] When `gh` or Go is updated to a new major version, re-test `SSL_CERT_FILE` and `GODEBUG=x509usefallbackroots=1`
- [ ] Re-test whether authenticated `gh` can run inside the retained sandbox boundary without a retry; do not add persistent exclusions without a scoped decision and matching tests.
