# Security Guide

This guide covers security best practices and emergency procedures for managing encrypted dotfiles with age and chezmoi.

## Table of Contents

1. [Security Overview](#security-overview)
2. [Emergency Key Rotation](#emergency-key-rotation)
3. [CI/CD Security Checks](#cicd-security-checks)
4. [Audit Trail](#audit-trail)
5. [Package Manager Supply Chain Defense](#package-manager-supply-chain-defense)
6. [Developer-Tool Update Workflow](#developer-tool-update-workflow)
7. [Best Practices](#best-practices)

## Security Overview

### Two-Layer Security Model

This repository uses a two-layer encryption model to protect sensitive data:

```text
key.txt.age (in repository, password-protected)
    ↓ Decrypt with password from 1Password
~/key.txt (local age identity/private key)
    ↓ Decrypt other encrypted files
encrypted_*.age (SSH config, Google IME dictionary, etc.)
```

**Key Points:**
- `key.txt.age` is stored in the repository, encrypted with a password (scrypt)
- The password is stored securely in 1Password
- Only those with the password can extract the age private key
- The age private key (`~/key.txt`) is used to decrypt other encrypted files
- **NEVER commit `~/key.txt` to the repository**

### What's Protected

- `key.txt.age` - Password-protected age private key
- `encrypted_*.age` - Age-encrypted sensitive files (SSH configs, etc.)
- All encryption uses the age tool with strong cryptographic primitives

## Emergency Key Rotation

**IMPORTANT:** This procedure is for emergencies only (key leak, device compromise, etc.). Do NOT perform routine key rotation unless necessary.

### When to Rotate

Rotate your age key immediately if:
- Your `~/key.txt` file is accidentally committed to a public repository
- Your device is lost, stolen, or compromised
- You suspect unauthorized access to your encrypted files
- You accidentally shared your age private key

### Rotation Steps

#### 1. Generate New Age Key

```bash
# Generate new age key pair
age-keygen --output ~/key.txt.new

# Backup the old key temporarily (in case rotation fails)
cp ~/key.txt ~/key.txt.backup
```

**Extract the new public key:**
```bash
grep "^# public key: " ~/key.txt.new
```

#### 2. Re-encrypt All Files

Navigate to your chezmoi source directory:
```bash
cd ~/.local/share/chezmoi
```

**Re-encrypt key.txt.age:**
```bash
# Create a secure temporary directory
TMPDIR="$(mktemp -d)"
chmod 700 "$TMPDIR"

# Encrypt the NEW private key with a password
# Note: key.txt.age is password-protected, not recipient-encrypted
age -p -o key.txt.age.new ~/key.txt.new
# Enter a strong password (store in 1Password immediately!)

# Verify the new encrypted file works (with error handling)
# This will prompt for the password you just set
age -d -o "$TMPDIR/test_decrypt.txt" key.txt.age.new
diff ~/key.txt.new "$TMPDIR/test_decrypt.txt" || {
  echo "ERROR: Re-encrypted file verification failed!"
  rm -rf "$TMPDIR"
  exit 1
}

# Replace old with new
mv key.txt.age.new key.txt.age

# Clean up the temporary directory
rm -rf "$TMPDIR"
```

**Re-encrypt other .age files:**
```bash
# Fail loudly on any step — never overwrite an encrypted file with an
# untrusted result. `set -o pipefail` makes pipeline failures fatal too.
set -euo pipefail

# Create a secure temporary directory
TMPDIR="$(mktemp -d)"
chmod 700 "$TMPDIR"
trap 'rm -rf "$TMPDIR"' EXIT

# Find all .age files (excluding key.txt.age)
git ls-files '*.age' | grep -v '^key\.txt\.age$'

# Extract and validate the new public key
NEW_PUBLIC_KEY=$(grep "^# public key: " ~/key.txt.new | sed 's/^# public key: //')
if [ -z "$NEW_PUBLIC_KEY" ]; then
  echo "ERROR: Could not extract public key from ~/key.txt.new" >&2
  exit 1
fi

# For each tracked .age file (excluding key.txt.age): decrypt with old
# key, re-encrypt with new key, verify decryption with the new key, then
# atomically replace the original. `set -euo pipefail` plus the verify
# step ensure any per-iteration failure aborts before the corresponding
# mv runs, so an .age file is never overwritten with an unreadable
# replacement. Files rotated in earlier iterations stay rotated.
while IFS= read -r F; do
  age -d -i ~/key.txt.backup -o "$TMPDIR/temp_decrypted.txt" "$F"
  age -r "$NEW_PUBLIC_KEY"   -o "$F.new"                     "$TMPDIR/temp_decrypted.txt"
  age -d -i ~/key.txt.new    -o /dev/null                    "$F.new"
  # Atomic replace only after the .new file has been proven decryptable.
  mv "$F.new" "$F"
done < <(git ls-files '*.age' | grep -v '^key\.txt\.age$')
```

#### 3. Update Local Key

```bash
# Replace old key with new key
mv ~/key.txt.new ~/key.txt
chmod 600 ~/key.txt

# Test that chezmoi can decrypt files
chezmoi diff
```

#### 4. Commit and Push Changes

```bash
cd ~/.local/share/chezmoi

# Verify no plaintext keys are being committed
git status
git diff

# Commit the re-encrypted files
git add key.txt.age
git add private_dot_config/google_ime/encrypted_google_ime_dictionary.txt.age
# Add any other re-encrypted .age files

git commit -m "security: rotate age encryption key

Re-encrypted all .age files with new age key due to [reason].

- Generated new age key pair
- Re-encrypted key.txt.age with new password
- Re-encrypted all sensitive files
"

git push
```

#### 5. Clean Up

```bash
# Securely delete old key backup
rm -f ~/key.txt.backup

# Update password in 1Password
# Store the new password for key.txt.age in 1Password
```

### Post-Rotation Checklist

- [ ] All `.age` files re-encrypted with new key
- [ ] `chezmoi diff` works without errors
- [ ] Changes committed and pushed to GitHub
- [ ] New password stored in 1Password
- [ ] Old key backup deleted
- [ ] Test recovery on different machine (optional but recommended)

## CI/CD Security Checks

This repository includes automated security checks that run on every push and pull request.

### What Gets Checked

The GitHub Actions workflow (`.github/workflows/security-checks.yml`) performs:

1. **Plaintext Key Detection**
   - Prevents accidental commit of `~/key.txt` (unencrypted private key)
   - Checks for common key file naming patterns
   - PASS: No plaintext key files found
   - FAIL: Plaintext key detected in commit

2. **Age Encryption Verification**
   - Verifies `key.txt.age` exists in repository
   - Validates all `.age` files are properly encrypted
   - Checks file format headers (`age-encryption.org/v1` or `-----BEGIN AGE ENCRYPTED FILE-----`)
   - PASS: All files properly encrypted
   - FAIL: Missing or corrupted .age files

3. **Secret Detection (gitleaks)**
   - Scans the full git history with gitleaks (version-pinned binary, checksum-verified)
   - On pull requests, fetches the protected base branch's `.gitleaks.toml` when available so the PR cannot weaken its own scanner config; fetch failures are fatal rather than silently falling back to defaults
   - Detects 150+ provider patterns, including every GitHub token variant (`ghp_`, `gho_`, `github_pat_`, …)
   - Config: `.gitleaks.toml` at the repo root (no repo-wide allowlists)
   - PASS: No secrets detected
   - FAIL: Potential secrets found

4. **AI Tool Update Policy and Permission Gate Invariants**
   - Verifies Claude Code updater policy source settings in `private_dot_claude/settings.json`
   - Requires `env.DISABLE_AUTOUPDATER="1"` and `autoUpdatesChannel="stable"`. Requires `enabledPlugins` to contain no `codex@` plugin. Requires `extraKnownMarketplaces` and its settings-reference alias `additionalMarketplaces` (Claude Code v2.1.232+), when present, to be objects that omit `openai-codex` and do not register `openai/codex-plugin-cc`. A match is `source.repo`, a git `source.url` (case-insensitive, ignoring a trailing `.git` or `/` and a `#` ref or query), or a `source.url` on `raw.githubusercontent.com` that points at that repo's `marketplace.json`. `source` is required and must be an object. `repo` and `url` are type-checked only when present. Requires `sandbox.filesystem` to be an object and `allowWrite` to be an array of strings. `permissions.additionalDirectories`, when present, must be an array of strings. `allowWrite`, `permissions.allow` `Edit` rules (a bare `Edit` included), and `additionalDirectories` are each converted by their prefix into a write grant (kind, anchor, path) and checked against `ALLOWED_WRITE_GRANTS` in `tests/codex/verify_claude_update_policy.py`, whose two allowlisted grants are sandbox grants (sandbox `/tmp`, sandbox `~/.ssh/known_hosts`), so the same path through `Edit` or `additionalDirectories` fails. A missing or non-object filesystem, a non-array `allowWrite` or `additionalDirectories`, or a non-string entry fails. Adding a write means updating `ALLOWED_WRITE_GRANTS` in the same change.
   - Requires `env.FORCE_AUTOUPDATE_PLUGINS` to stay unset in Claude settings
   - Requires the `permissions.ask` subset in `REQUIRED_ASK_ENTRIES` (`tests/codex/verify_claude_update_policy.py`): Git commit/push/reset/clean, `rm`, chezmoi apply, all `gh api` calls, the listed GitHub PR/issue writes, and the three Atlassian MCP patterns `mcp__claude_ai_Atlassian_Rovo__create*`, `mcp__claude_ai_Atlassian_Rovo__transition*`, and `mcp__claude_ai_Atlassian_Rovo__addCommentToJiraIssue`. These guard matching invocations, not every possible push/write path; source checks do not prove runtime MCP prompt behavior. Task-scoped conversation agreement is separate ([permission policy](agent-permissions.md)).
   - Requires the nine credential `Read(...)` entries in `REQUIRED_DENY_ENTRIES`, including directory-wide `~/.aws/**` (not separate AWS config/credentials files). For `~/.config/gcloud/**` and `~/.terraform.d/**`, these remain the user-managed tool-permission layer recorded in [ADR 0001](adr/0001-claude-code-sandbox-git-least-privilege.md). Path-rule validation also rejects unanchored and unsupported file-tool rules.
   - Requires `permissions.allow` to stay free of `Bash(codex exec:*)`, broad `npm run` / `yarn run` / `cargo run` rules in both wildcard spellings, and the disabled plugin's `Skill(commit-commands:commit-push-pr)` entry. The full forbidden set is `FORBIDDEN_ALLOW_ENTRIES`; this does not prohibit all arbitrary code execution or guarantee every invocation reaches the classifier.
   - Requires `permissions.defaultMode` not to be `"bypassPermissions"`, so the baseline does not skip normal permission checks. Some explicit asks can still survive bypass mode; this is not a claim that every pinned ask becomes inert. This does not cover the `--dangerously-skip-permissions` CLI flag; `permissions.disableBypassPermissionsMode` is deliberately not set in this baseline.
   - Permission-list checks are required-subset / forbidden-entry, not exact-list: other legitimate entries can be added. `allowWrite`, `Edit` allow rules, and `additionalDirectories` are one write-grant allowlist, described above. In contrast, `sandbox.excludedCommands` must be exactly `[]`; bare, blanket, and narrow exclusions all require a deliberate policy/test change, not silent reintroduction. This preserves permission-controlled retries rather than widening the sandbox boundary ([ADR 0002](adr/0002-claude-code-sandbox-gh-investigation.md)).
   - PASS: Claude/Codex update policy and permission gate source settings match ADR 0026 / ADR 0036
   - FAIL: Claude/Codex source settings drift from ADR 0026 / ADR 0036

### How It Works

The workflow uses:
- **gitleaks** - Secret scanning across full git history (version-pinned + checksum-verified)
- **zizmor** - GitHub Actions workflow hardening lint (via the reusable workflow called by Security Checks)
- **Python** - Static checks for JSON policy invariants
- **Shell scripts** - Lightweight checks without external dependencies
- **No password required** - CI cannot decrypt files (password not stored)

### Limitations

- Cannot verify decryption (no password in CI)
- gitleaks detects structured secrets, not unstructured PII (names, card numbers)
- A local pre-commit hook is bypassable with `--no-verify`; required CI is the fail-closed merge gate, and GitHub push protection adds server-side prevention subject to repository bypass policy
- Manual review still important for sensitive changes

### If CI Fails

1. **Review the error message** - Identifies which check failed
2. **Remove sensitive data** if detected
3. **Fix corrupted .age files** if encryption check failed
4. **Verify you didn't commit `~/key.txt`** (plaintext key)

If you believe a gitleaks result is a false positive, prefer removing or rewriting the fixture. If an allowlist is genuinely required, add the narrowest scoped entry to `.gitleaks.toml`. For pull requests, the scan uses the protected base branch's config, so an allowlist added in the same PR will not affect that PR until the trusted base config is updated by a separate reviewed change or maintainer-approved process.

### Workflow dependency lockfile

All four workflows, including the reusable secret scanner and the lockfile verifier itself, are onboarded to `.github/workflows/actions.lock`. Existing full commit SHA references remain unchanged. The lockfile also records source repository identities and can cover transitive action calls; the four current actions are Node actions with no nested action calls.

Use `gh-actions-lock` v0.2.0 to regenerate and verify the lockfile from the repository root:

```sh
gh extension install github/gh-actions-lock --pin v0.2.0
gh actions-lock --no-narrow
gh actions-lock --verify-local --no-narrow
gh actions-lock --verify --no-narrow
```

`--no-narrow` preserves the existing SHA references instead of converting them to tags. The offline check only checks coverage; the online check also verifies upstream provenance. SHA-reference warnings are expected under this policy and do not replace error checks. Re-run generation whenever workflows or action dependencies change; never edit the lockfile by hand. Review changed commit SHAs and investigate changes to `owner_id` or `repo_id` before merging.

The **Actions Lockfile** workflow performs online verification on pull requests and pushes to main/master, using read-only permissions and no automatic commits. Its CLI is pinned to a release tag, not independently checksum-verified, and is itself outside the action lockfile's coverage. For a temporary local installation, set `XDG_DATA_HOME`, `XDG_STATE_HOME`, and `XDG_CACHE_HOME` to directories under a private temporary directory for every `gh` command above; leave the authentication configuration unchanged.

Dependabot retains its weekly schedule and seven-day cooldown. GitHub documents that updates to onboarded actions also update the lockfile in the same PR. This repository's first such update still needs observation. If an update leaves the lockfile out of sync, regenerate it on that PR's branch and review the additional diff before merging.

The lockfile covers action code, not runner images, tool versions, or downloads made by `run:` steps (`curl`, Homebrew, npm, or pip). Reusable workflow calls remain unchanged: their action dependencies use the lockfile in the defining repository at the referenced revision. External callers adopting a new revision can therefore be affected; execution from other repositories has not been validated as part of this trial.

To roll back the trial, remove `actions.lock`, `verify-actions-lock.yml`, and this documentation section. Existing SHA pins remain in place. No Require lockfile policy or branch protection changes are part of this rollout.

References: [GitHub lockfile guide](https://docs.github.com/en/actions/how-tos/secure-your-work/lock-workflow-dependencies), [official verifier example](https://github.com/github/gh-actions-lock/blob/main/.github/workflows/verify-lockfile.yml).

### Secret-scanning layers (and other repos)

The same baseline applies beyond CI (see [ADR 0028](./adr/0028-gitleaks-secret-scanning-baseline.md)):

- **Local (L2)** — a gitleaks `pre-commit` hook is installed globally via `init.templateDir` (`~/.git-template/hooks/pre-commit`); new clones inherit it only when no `pre-commit` hook already exists. Existing repos with old git-secrets/custom hooks need manual inspect/replace/chain migration because git templates never overwrite hooks. Bypassable with `--no-verify`.
- **CI (L3)** — gitleaks + zizmor, authoritative once configured and required by branch protection. Other repos get the same gate with one line: `uses: toku345/dotfiles/.github/workflows/secret-scan.reusable.yml@<commit-sha-or-version-tag>` (`@main` is a convenience tradeoff, not the hardened default).
- **Server (L3)** — enable GitHub secret scanning + push protection per repo (free on public repos). Repository push protection blocks detected secrets before they land, but users with write/bypass privileges can bypass or request bypass depending on repository policy; use delegated bypass or equivalent controls when bypass review must be enforced.
- **Fleet sweep (L4)** — `repo-security-audit` reports posture across all repos; `repo-security-audit --history-sweep` runs gitleaks over each repo's full history.

## Audit Trail

Git history serves as the audit trail for encrypted files:

- **Change history**: `git log --follow -- '*.age'` tracks all changes
- **Diff check**: `git diff` shows which files changed (content is encrypted)
- **Commit messages**: Document reasons for important changes

### View Encrypted File History

```bash
# All .age file changes
git log --oneline --name-only -- '*.age'

# Specific file history
git log --follow -- key.txt.age

# Recent changes with dates
git log --pretty=format:"%h %ad %s" --date=short -- '*.age'
```

### Best Practices for Audit Trail

1. **Meaningful commit messages** - Explain why encrypted files changed
2. **Separate commits** - Don't mix encrypted file changes with other changes
3. **Review before push** - Always check `git diff` before pushing

## Package Manager Supply Chain Defense

Hardening defaults are committed for npm/bun, pip, and uv to mitigate the class of attack exemplified by [Mini Shai-Hulud](https://blog.flatt.tech/entry/mini_shai_hulud) (2026-04, npm postinstall + malicious bun runtime download) and the `lightning@2.6.2/2.6.3` PyPI compromise (2026-04).

For the broader developer-environment update policy covering VS Code extensions, Homebrew/Linuxbrew, apt, asdf, Codex, Claude, and high-privilege CLIs, see [ADR 0026](adr/0026-development-update-policy.md). The ADR records the policy; concrete enforcement is partial and is tracked via the follow-up issues linked there.

### Defenses in place

| File | Setting | Effect |
| --- | --- | --- |
| `~/.npmrc` | `ignore-scripts=true` | Disables `pre/postinstall` lifecycle scripts for **npm only**. Blocks the most common arbitrary-code-execution vector. |
| `~/.npmrc` | `min-release-age=7` | Time-based isolation for **npm only**. Refuses npm versions published within the last 7 days (unit is days; npm ≥ 11.10.0). Reduces exposure to freshly published malicious versions that bypass lifecycle-script gating by running at require/import time. Mirrors bun's `minimumReleaseAge` and uv's `exclude-newer`. |
| `~/.bunfig.toml` | `[install] minimumReleaseAge = 604800` | Time-based isolation for bun's npm package manager. Refuses npm packages younger than 7 days (in seconds). Mirrors uv's `exclude-newer`. |
| `~/.bunfig.toml` | `[install] ignoreScripts = true` | Disables lifecycle scripts for **bun only**. bun does not honor `~/.npmrc`'s `ignore-scripts`, so this is a separate defense, not a backup. As a global toggle it skips scripts even for packages listed in a project's `trustedDependencies`. |
| `~/.config/pip/pip.conf` | `[install] only-binary = :all:` | Refuses sdists; installs pre-built wheels only. Prevents `setup.py` / build-backend code from executing at install time. |
| `~/.config/uv/uv.toml` | `exclude-newer = "7 days"` | Time-based isolation: refuses to resolve PyPI distributions uploaded within the last 7 days. Most malicious versions are detected and yanked inside this window. |
| `~/.config/uv/uv.toml` | `no-build = true` | Refuses sdists; installs pre-built wheels only. Mirrors pip's `only-binary = :all:`. Prevents PEP 517 build-backend / `setup.py` code from executing at install time — `exclude-newer` alone does not close this path. |

All three time-based settings (`min-release-age`, `minimumReleaseAge`, `exclude-newer`) are expressed as **durations**, not absolute dates, so the cooldown window slides automatically — no periodic maintenance is required. If a value blocks a legitimately-needed fresh package, dependency resolution selects an eligible older version when constraints allow; otherwise it fails closed.
`chezmoi apply` also fails loudly when `npm` exists but is older than 11.10.0, because older npm versions do not enforce `min-release-age`. The apply-time gate also checks the default effective npm config from a temporary empty directory, so project-local `.npmrc` files do not affect the check. Per-command or per-project recovery overrides are still intentional escape hatches; they should only be used in the isolated recovery workflow below.

### Defense scope (what is and isn't blocked)

A few subtleties that are easy to read past in the table above:

- **Time-based isolation does not stop build-time code execution.** uv's `exclude-newer` only filters which distributions are *resolvable*; once a sdist is selected, its `setup.py` / PEP 517 build backend still executes arbitrary Python at install time. `no-build = true` is what closes that path. pip's `only-binary = :all:` plays the same role. Treat `exclude-newer` and `no-build` as complementary, not redundant.
- **`ignore-scripts=true` silently skips lifecycle scripts.** Many npm packages legitimately rely on `postinstall` to fetch platform binaries or run native builds. Under this default, `npm install` / `bun install` succeed but the runtime later fails with a missing module or binary. When such a failure is suspected, follow the *isolated recovery* flow in the next section rather than relaxing the defense in the daily project tree.
- **Lifecycle-script gating does not stop require-time code execution.** `ignore-scripts` / `ignoreScripts` only block `pre/postinstall` hooks. A malicious version whose payload lives in the package main entry runs when application code `require`s/`import`s it — the script gate never sees it. The `min-release-age` / `minimumReleaseAge` cooldown reduces exposure to fresh poisoned versions that are likely to be yanked inside the window. Treat the script gate and the cooldown as complementary, not redundant.
- **`~/.npmrc` and `~/.bunfig.toml` are independent.** Disabling scripts in one file does not cover the other tool — see the table above.

### Recovery workflow (when a package legitimately needs lifecycle scripts)

The per-tool flags interact with the user-global defenses in different —and easy-to-misread — ways:

- `npm install --ignore-scripts=false <pkg>` re-enables lifecycle scripts for the **entire invocation**, including every transitive dependency —not just `<pkg>`. A single recovery command therefore widens the trust surface across all packages being resolved at the same time.
- bun's `--ignore-scripts` flag is a boolean toggle (`bun install/add --ignore-scripts`); it has no `=false` form. Even disabling the setting via a project-local `bunfig.toml [install] ignoreScripts = false` only governs the *project's own* scripts unless dependency scripts are also trusted (defaults plus `trustedDependencies`).
- Under user-global `~/.bunfig.toml` `ignoreScripts = true`, `bun add --trust` and `trustedDependencies` alone do **not** restore a dependency's lifecycle scripts — verified empirically against bun 1.3.3. Two paths actually unblock them under that global default: `bun pm trust <pkg>` (post-install retry; scoped to the named deps) and a project-local `bunfig.toml` setting `ignoreScripts = false` combined with `trustedDependencies`.

The recommended workflow is to do recovery in a **throwaway project**, verify the scripts work and the lockfile/trust list are clean, then carry only the audited metadata (and the per-project override, if needed) back to the main workspace:

```bash
# 1. Spin up an isolated workspace outside the daily project tree.
mkdir -p "/tmp/recovery-$(date +%s)" && cd "$_"
echo '{"name":"recovery","private":true}' > package.json

# 2. Install so the lockfile reflects the real dependency graph.
#    bun: dep scripts are blocked by default — review what bun blocked
#    and, if any are required, retry with `bun pm trust` (overrides
#    user-global ignoreScripts for those exact packages).
bun install <pkg>
bun pm untrusted
bun pm trust <pkg>
#    npm: re-running scripts is invocation-wide — only do this in the
#    throwaway, never in the main workspace.
npm install --ignore-scripts=false <pkg>

# 3. Audit the lockfile diff (trusted deps, transitive surface, sources)
#    before copying the dependency entry back into the real project.
#    For bun, also commit the resulting `trustedDependencies` entry. If
#    the package's scripts must also run in the main repo's daily
#    install (rare; most native deps publish prebuilt binaries), add a
#    project-local `bunfig.toml` with `[install] ignoreScripts = false`
#    so the override is repo-scoped and does not weaken any other
#    project. The user-global defenses stay intact throughout.
```

Temporary overrides for the non-script gates differ by tool:

```bash
# npm: widen the cooldown for an urgent patch newer than the window.
# Invocation-wide (affects every transitive dep resolved in the command), so
# run it only in the throwaway recovery workspace and audit the lockfile diff.
# npm has no per-package exclude, unlike bun's minimumReleaseAgeExcludes.
npm install --min-release-age=0 <pkg>

# bun: widen the cooldown
#   per-invocation:
bun add --minimum-release-age 0 <pkg>
#   per-project (edit project-local bunfig.toml):
#     [install]
#     minimumReleaseAge = 0
#   per-package (persistent, in ~/.bunfig.toml):
#     [install]
#     minimumReleaseAgeExcludes = ["@types/node", "typescript"]

# pip: allow sdist for a specific package that ships no wheel.
# Must disable the global only-binary in the same invocation, otherwise
# the two flags are additive and pip exits with "No matching distribution".
# Use the CLI form — it takes the highest precedence over pip.conf and
# avoids the ambiguity of env→config merging for cumulative options:
pip install --only-binary=:none: --no-binary=<pkg> <pkg>

# uv: temporarily widen the time window (per-invocation, no config edit)
UV_EXCLUDE_NEWER="0 seconds" uv pip install <pkg>
# or persistent per-package override in ~/.config/uv/uv.toml:
#   exclude-newer-package = { foo = "0 seconds" }
# Note: `uv add --exclude-newer=...` writes the value into pyproject.toml
# (project-scoped persistent), so it is not actually a one-shot override.

# uv: allow sdist for a specific package that ships no wheel.
UV_NO_BUILD=0 uv pip install <pkg>
# or persistent per-package override in ~/.config/uv/uv.toml:
#   no-build-package = ["foo"]
```

Use overrides only for the single command (or single project) that needs them — never edit the user-global config files to weaken defaults.

### Verification

```bash
npm config get ignore-scripts                     # → true
npm --version                                     # → 11.10.0 or newer
npm config get before                             # → timestamp about 7 days ago
grep -E 'minimumReleaseAge|ignoreScripts' ~/.bunfig.toml
pip config list                                    # → install.only-binary = :all:
grep -E 'exclude-newer|no-build' ~/.config/uv/uv.toml  # → both settings present
```

## Developer-Tool Update Workflow

Editor extensions, OS package managers, high-privilege CLIs, and AI coding tools are update channels that can each become an arbitrary-code-execution path. [ADR 0026](adr/0026-development-update-policy.md) sets the policy: move routine updates into reviewable windows, but keep security updates timely. This section is the operational runbook for the AI-tool and high-privilege-CLI surface, with the implemented Homebrew/asdf controls and documented VS Code manual setup below.

### Claude Code and Codex (AI coding tools)

Committed in `~/.claude/settings.json`:

| Key | Value | Effect |
| --- | --- | --- |
| `env.DISABLE_AUTOUPDATER` | `"1"` | Disables automatic updates for **both the Claude Code binary and all plugins**, including the built-in `claude-plugins-official` marketplace. This is the global kill switch. |
| `autoUpdatesChannel` | `"stable"` | When an update does run through `claude update`, or if the kill switch is ever unset on a machine, follow the stable channel — a build that is typically ~1 week old and skips versions with major regressions. This approximates the 7-day routine-update delay, but it is a release-channel policy rather than a hard package-age gate. |

This user-level settings file does not register the `openai-codex` marketplace or enable `codex@openai-codex`. It is not a marketplace allowlist. Claude Code's hard marketplace-source gate is the managed-settings-only `strictKnownMarketplaces`. Deploy that separately if non-allowlisted marketplace additions must be blocked before network or filesystem access.

**Plugin auto-updates are covered by the kill switch.** The official marketplace defaults to auto-update *on*, but `DISABLE_AUTOUPDATER` overrides that for plugins as well as the binary — so the plugins that drive internal automation (`pr-review-toolkit` behind the `/pr-review` gate, `commit-commands`, `hookify`, etc.) stay frozen until a reviewed update. **Do not set `FORCE_AUTOUPDATE_PLUGINS=1`** — that flag re-enables plugin auto-updates even while the binary updater is disabled, which is the opposite of this policy.

Intentional plugin updates are manual and reviewed: before updating, record the marketplace name, installed plugin versions or SHAs (`claude plugin list --json`), and the source diff or release notes to inspect. Then run `claude plugin marketplace update <marketplace>` followed by a target-specific update such as `claude plugin update pr-review-toolkit@claude-plugins-official`, record the after versions or SHAs with `claude plugin list --json`, and smoke-test the affected automation (for example, a small `/pr-review` run on a trivial branch when `pr-review-toolkit` changes, since its specialist agents are reused via `agentType`). The quarterly review window and component-specific bump checklists for these plugins live in [docs/claude-code-plugins.md](claude-code-plugins.md#定期更新チェックリスト). cc-session-finder is an optional, manually installed tool outside this repository's installer, version-pin, and quarterly-update management; users choose and review the version they install or update. Existing binaries and MCP entries are preserved; any scoped registration removal requires separate approval and must preserve source histories and index-only archives. See the [manual-use and migration notes](codex.md#cc-session-finder-cli).

Install Claude Code with the official native installer. For routine installs or reinstalls that should follow the delayed channel, download the installer first, record the digest, inspect the file, and only then execute it so download failures and unexpected script changes are visible:

```bash
set -euo pipefail

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
curl -fsSL https://claude.ai/install.sh -o "$tmp"
openssl dgst -sha256 "$tmp"
${PAGER:-less} "$tmp"
bash "$tmp" stable
```

For routine native-installer updates, use `claude update` after `autoUpdatesChannel=stable` is present in `~/.claude/settings.json`. Avoid npm-based install/update paths for this machine; explicit latest-channel installs belong only in the cooldown-bypass cases below.

Repeatable verification: run `python3 tests/codex/verify_claude_update_policy.py` from the chezmoi source directory. After applying source changes, `chezmoi diff -- ~/.claude/settings.json` should show no unintended drift for the managed user settings.

### High-privilege CLIs and casks

These tools run with privileges that touch credentials, source control, cloud accounts, containers, or input devices, so an auto-pulled compromised release is high-impact. Review release notes before upgrading; pinning is acceptable, but each pin needs at least a quarterly manual review so security fixes are not missed:

- `codex`, `claude` — AI tools and their plugin systems
- `gh` — GitHub auth/token; `op` — 1Password CLI, a direct path to the vault that Mini Shai-Hulud targets
- `docker` / container tooling
- cloud CLIs (`aws`, `gcloud`), credential/session helpers
- `karabiner-elements` (input monitoring), editor casks (VS Code, etc.)

**Manual update flow:** Follow the [Homebrew update runbook](homebrew-update.md#通常更新). Flag high-impact tools and Formulae whose impact cannot be determined for individual review, including when they appear as dependencies. The user reviews the dry-run and can authorize the agent to upgrade eligible Core Bottles. Routine Formulae may be approved together, and each Formula requiring individual review needs its own approval. The user runs `brew update` and handles Casks, third-party taps, source builds, cleanup, and trust registration. The user updates `gh` through the runbook's explicit Bottle verification procedure and updates Codex and Claude Code separately after reviewing the release notes and time since publication.

### Homebrew and asdf update controls

Committed so routine OS-package and runtime updates are deliberate, not implicit. Homebrew policy is canonical in `~/.homebrew/brew.env`; the run-once bootstrap exports the subset that is safe before the managed file and GitHub CLI authentication are available. The asdf config remains OS-agnostic and shell-scoped.

| Location | Setting | Effect |
| --- | --- | --- |
| `~/.homebrew/brew.env` | `HOMEBREW_NO_AUTO_UPDATE=1` | No implicit `brew update` on install — installing a formula no longer silently pulls fresh metadata for everything. |
| same | `HOMEBREW_NO_INSTALL_UPGRADE=1` | `brew install <x>` no longer upgrades already-installed formulae as a side effect. |
| same | `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` | After an install/upgrade, do not run the extra outdated-dependent check/auto-upgrade pass. `NO_INSTALL_UPGRADE` alone does not cover this (verified against Homebrew 5.1.14). The requested formula/cask dependency plan can still include dependencies, and those dependencies are part of the reviewed change. Trade-off: outdated dependents and broken linkage are not auto-repaired; use `brew linkage --test`, then `brew upgrade <dependent>` for reviewed outdated dependents or `brew reinstall <dependent>` for broken linkage. |
| same | `HOMEBREW_CASK_OPTS=--require-sha` | Refuse casks without a checksum (macOS-relevant; inert on Linux). Checksum-free software is reviewed as a separate vendor distribution rather than installed by bypassing this setting. |
| same | `HOMEBREW_UPDATE_TO_TAG=1` | Keep Homebrew itself on the latest stable tag even if a developer command has enabled developer mode. |
| same | `HOMEBREW_VERIFY_ATTESTATIONS=1` | Verify `homebrew/core` Bottle build provenance with an authenticated GitHub CLI. This does not cover casks, third-party taps, or source builds. |
| `~/.config/asdf/.asdfrc` | `plugin_repository_last_check_duration = never` | Never auto-sync the asdf plugin short-name repository (default: every 60 min). |
| `~/.config/asdf/.asdfrc` | `disable_plugin_short_name_repository = yes` | Disable the short-name plugin repository entirely; add plugins by explicit Git URL only. |

**Note (ask mode):** Homebrew may skip its prompt when the named upgrade has no additional changes to confirm, and skips the prompt without a TTY. Review an explicit dry-run before invoking the upgrade. Keep the deprecated `HOMEBREW_ASK` and the opt-out `HOMEBREW_NO_ASK` unset.

**Operational rules (asdf):** pin exact versions in `.tool-versions` (never `latest`); do not run `asdf install <tool> latest` or `asdf plugin update --all`; update a runtime only when intentionally reviewing that upgrade.

**Scope limitation (Homebrew):** Homebrew reads the user environment file for invocations that resolve the managed home, including interactive and non-interactive shells. An invocation that changes `HOME`/`XDG_CONFIG_HOME`, runs as another user, or cannot read the managed file does not receive these controls. Homebrew itself rejects normal package operations as root. The run-once bootstrap uses its explicit safe subset before the managed file is applied.

**Scope limitation (asdf):** these controls are **shell-scoped**. `~/.config/asdf/.asdfrc` is read only because `dot_bashrc`/`config.fish` export `ASDF_CONFIG_FILE` to point at it; an asdf invocation that does not inherit that environment (a non-interactive script, cron job, or GUI-launched process) falls back to asdf's default `~/.asdfrc` (absent) and its built-in defaults, where the short-name repository is **enabled**. This is acceptable today because the hardened action — `asdf plugin add <short-name>` — is run interactively and no repo automation calls asdf. If a non-rc asdf path is ever added, manage `~/.asdfrc` (e.g. a symlink to the XDG file) to close it.

The reviewed Homebrew helpers can discover and remember smoke commands. Automatic selection is bound to the named installation rather than an arbitrary same-name executable on PATH, and that binding is rechecked after upgrade. Manual checks remain user-selected commands. Pre-update probes run without stdin, with a ten-second deadline and one-second termination grace for their process group; successful probes are remembered even if the upgrade is subsequently declined or blocked. Per-package settings are local, private JSON files; writes reread the current file under a per-package lock and replace only the requested field. See the [helper runbook](homebrew-update.md) for settings and recovery.

**Homebrew updates** use the standard [runbook](homebrew-update.md#通常更新) with the managed checksum and Bottle attestation settings and a separate review of the update scope. The existing helpers are optional when extra release, dependency, or post-upgrade checks are useful. The runbook lists the checks and scope of each helper.

### mise update controls

Language runtimes and provenance-attested CLIs are managed by mise ([ADR 0041](adr/0041-mise-for-cli-and-runtime-management.md)); the runbook is [mise.md](mise.md). The global config and lock are chezmoi-managed under `private_dot_config/mise/`.

| Setting | Effect |
| --- | --- |
| `minimum_release_age = "48h"` | `mise lock --bump` skips releases younger than 48 hours for non-exact requests (`latest`, prefixes). Exact versions bypass it, so the config never contains them. |
| `locked = true`, `locked_scopes = ["global"]` | Global tools install only what `mise.lock` records; project configs without a lock keep working. |
| `locked_verify_provenance = true` | Re-run provenance checks on install instead of trusting a previous result. |
| `auto_install` / `exec_auto_install` / `not_found_auto_install` = false | No implicit downloads from shims, hooks, or non-interactive shells; installs happen only via an explicit `mise install`. |

A CLI is listed in mise only when the lock records `provenance` (cosign, GitHub attestations, SLSA, or minisign) for every locked platform; checksum-only CLIs stay on Homebrew. A lock diff that drops `provenance` for an existing CLI blocks the update. Resolving new versions trusts mise's metadata services (mise-versions, mise-java); re-installs are pinned by the lock checksum.

### VS Code extensions and updates

VS Code's extension marketplace is an update channel: an auto-updating extension can pull compromised code that runs with editor — and, via tasks/debuggers, shell — privileges. ADR 0026 requires extension auto-update off, update checks on, manual application updates, and workspace trust restricted. This is **documented as manual machine setup** rather than chezmoi-managed: the settings file is app-owned (VS Code rewrites it), full of personal settings, and lives at platform-specific macOS-only paths, so a managed file would churn and risk clobbering personal config for marginal benefit.

Set these in VS Code user settings (`Cmd+,` -> *Open Settings (JSON)*), for whichever build you run. macOS default-profile paths:

- Stable: `~/Library/Application Support/Code/User/settings.json`
- Insiders: `~/Library/Application Support/Code - Insiders/User/settings.json`

If you use VS Code Profiles, use the Settings editor's **Apply Setting to all Profiles** action when possible, or apply and verify these settings in each active profile's settings file as well as the default user settings. Profile settings live under `User/profiles/<profile ID>/settings.json`; on macOS:

- Stable profile: `~/Library/Application Support/Code/User/profiles/<profile ID>/settings.json`
- Insiders profile: `~/Library/Application Support/Code - Insiders/User/profiles/<profile ID>/settings.json`

A profile `settings.json` exists only after that profile overrides settings. Always verify the effective value in the active profile through VS Code's Settings UI; if the active profile has no profile settings file, also verify the default user settings and keep using VS Code's **Apply Setting to all Profiles** action for these four controls.

```jsonc
{
  "extensions.autoUpdate": false,                          // extensions do not auto-update
  "extensions.autoCheckUpdates": true,                     // but available updates are still surfaced
  "update.mode": "manual",                                 // the app updates only on request
  "security.workspace.trust.untrustedFiles": "newWindow"   // untrusted files open in a restricted window
}
```

Verify every VS Code build/profile that exists on the machine: Stable default, Insiders default if installed, and every active profile settings file. Swap in `Code - Insiders` or a `User/profiles/<profile ID>/settings.json` path as needed:

```bash
S="$HOME/Library/Application Support/Code/User/settings.json"
jq '{autoUpdate: ."extensions.autoUpdate", autoCheck: ."extensions.autoCheckUpdates", update: ."update.mode", trust: ."security.workspace.trust.untrustedFiles"}' "$S"
# expect: autoUpdate=false, autoCheck=true, update="manual", trust="newWindow"
```

The `jq` check works when `settings.json` is strict JSON. If the file uses JSONC comments or trailing commas, verify in VS Code's Settings JSON view or use a JSONC-capable parser.

Checklist before treating a machine/build/profile as compliant:

- Identify the active VS Code build and profile for the window you use.
- Apply or verify the four settings in the default user settings and in every active profile settings file.
- If Settings Sync is enabled, confirm the synced profile keeps the same values after sync completes or after any sync conflict/restore.
- Re-run this checklist whenever the machine, VS Code build, active profile, or Settings Sync state changes.

As of 2026-06-03, all four controls were verified by hand on the current Macs. Treat that as dated evidence, not a permanent invariant: rerun the checklist for every new or rebuilt Mac, new VS Code build, new or switched profile, Insiders install, Settings Sync enablement, or Settings Sync conflict/restore. If Settings Sync is enabled, set these in the synced profile so they propagate instead of being overwritten.

**Editor-migration note:** moving to a single-binary editor without an extension marketplace (e.g. Helix, or Lem) would *remove* this attack surface only if the editor is installed through the [Homebrew update procedure](homebrew-update.md#通常更新) and no separate editor plugin/package updater is enabled. Treat such a migration as a net supply-chain reduction under those conditions; re-evaluate this subsection if VS Code is retired.

### When to bypass the cooldown

Standard Homebrew upgrades have no fixed cooldown. The optional Homebrew helpers default to a 48-hour cooldown, with explicit per-package settings (including zero hours). mise uses the same 48-hour `minimum_release_age`; bypass it per tool with `MISE_CONFIG_DIR=<source>/private_dot_config/mise mise lock --global --bump --minimum-release-age 0d <tool>` against the chezmoi source (see [mise.md](mise.md)). Other routine update channels follow their existing policy. A zero-hour helper setting waives age waiting only; unverifiable release metadata still requires a reasoned exception, and integrity failures remain fatal. The cooldown must not delay security fixes. Apply an update immediately (skip the cooldown) when:

- a security advisory or CVE fix names the version, or there is an active exploit, or
- it is a break/fix needed to restore work, or
- it is an OS security update.

Security-sensitive libraries — `git`, `curl`, `openssl`, `ca-certificates` — must **not** be long-term pinned; update them promptly. The cooldown reduces exposure to *malicious* fresh releases; it must never delay a *fix* for a known-exploited bug.

## Best Practices

### Daily Operations

1. **Never commit plaintext keys**
   - Keep `~/key.txt` outside git-tracked directories
   - Only commit `key.txt.age` (password-protected)
   - CI will catch accidental commits

2. **Store passwords securely**
   - Use 1Password for the `key.txt.age` password
   - Enable 2FA on 1Password
   - Keep Emergency Kit in secure physical location

3. **Minimize exposure**
   - Only decrypt when needed
   - Use secure temporary directories (`mktemp -d` with `chmod 700`)
   - Clean up decrypted files immediately

4. **Regular backups**
   - 1Password Emergency Kit (printed, in safe)
   - GitHub repository (encrypted files)
   - See [backup-restore.md](./backup-restore.md) for details

### Before Committing

```bash
# Always review what you're committing
git status
git diff

# Check for secrets locally (requires gitleaks; same engine as CI)
gitleaks dir . --no-banner --redact      # working tree
gitleaks git . --no-banner --redact      # full history

# Verify encrypted files. Aggregates failures and exits non-zero so this
# block is safe to embed in CI / pre-commit, not just eyeball checks.
(
  set -uo pipefail
  failed=0
  while IFS= read -r f; do
    if ! head_line=$(head -n 1 "$f"); then
      echo "ERROR: cannot read $f" >&2
      failed=1
      continue
    fi
    if printf '%s\n' "$head_line" | grep -qE 'age-encryption.org|BEGIN AGE ENCRYPTED'; then
      echo "OK: $f"
    else
      echo "ERROR: $f does not look like an age file" >&2
      failed=1
    fi
  done < <(git ls-files '*.age')
  exit "$failed"
)
```

### Key Management

1. **Rotation Policy**
   - No routine rotation required for personal dotfiles
   - Rotate only in emergencies (see [Emergency Key Rotation](#emergency-key-rotation))
   - Document reason for rotation in commit message

2. **Access Control**
   - Keep `key.txt.age` password to yourself
   - Don't share age private key (`~/key.txt`)
   - Review repository access regularly

3. **Audit Trail**
   - Git history tracks all changes to encrypted files
   - Commit messages should explain sensitive changes
   - Monitor notifications for unexpected changes

### GitHub CLI Token

GitHub CLI (`gh`) の token は、期限付きにし、`workflow` scope を外して運用する。git の HTTPS 認証もこの token を使う。

**理由**: `workflow` scope を持つ OAuth token は、`.github/workflows/` を直接書き換えられる。書き換えた workflow で、CI の secrets や OIDC で得たクラウド権限を持ち出せる。scope を外すと、この token が漏れても、AI エージェントが乗っ取られても、GitHub が `workflow` scope を要求する workflow ファイルの更新は拒否される。同じ内容の workflow が同じリポジトリの別ブランチにすでにある場合のように、scope なしで許可される更新もある。既存の workflow が実行するリポジトリ内のコードの改ざんや、別の認証経路は、これでは防げない。参考: [HCSEC-2026-64](https://discuss.hashicorp.com/t/hcsec-2026-64-security-update-regarding-hashicorp-ci-systems/78844) (HashiCorp の CI 侵害)。

**期限付きにする効果と限界**: access token は短命で、gh は保存した refresh token で更新する。漏れた access token を悪用できる期間は短くなる。端末が侵害され、refresh token を取り出せる状態には効かない。保存先は `gh auth status` で確認する (通常は keyring。使えない環境では平文ファイルになることがある)。`--expiring` は発行の希望で、期限なしの token が返ることもある。

**完了条件** (ログイン・scope の変更のたびに確認する)

```bash
gh auth status -h github.com --active   # Token scopes に workflow がなく、Token expires が表示されること
```

**workflow ファイルを変更した commit を push するとき**

push が `refusing to allow an OAuth App to create or update workflow ... without workflow scope` で拒否されたら、その間だけ scope を付ける。push が失敗しても、必ず外して完了条件を確認する。

```bash
gh auth refresh -h github.com -s workflow                 # 付与 (ブラウザ認可)
git push
gh auth refresh -h github.com --remove-scopes workflow    # push の成否にかかわらず外す
gh auth status -h github.com --active
```

`gh pr merge` で workflow ファイルを変更する PR (Dependabot による Actions 更新を含む) をマージするときも、同じく一時的に scope を付ける。通常の push、PR 作成、GitHub UI でのマージには影響しない。

**ログインし直すとき**

`gh auth login` は `workflow` scope を付けて発行することがある (gh 2.x で観測)。ログイン後に完了条件を確認し、付いていれば外す。

```bash
gh auth login -h github.com --expiring
gh auth refresh -h github.com --remove-scopes workflow
gh auth status -h github.com --active
```

**git credential helper**

期限付き token は、git が gh から都度受け取る必要がある (`osxkeychain` に保存した token は期限切れになる)。helper の設定は chezmoi 管理外の `~/.config/git/config.local` に置く。`gh auth setup-git` や、`gh auth login` / `refresh` の対話で git 認証を許可すると、gh は chezmoi 管理下の `~/.config/git/config` に書き込み、次の `chezmoi apply` で消える。書き込まれた場合は削除し、次の設定に揃える。

この節の helper 設定は macOS 向け。headless Linux は SSH で push する ([headless-linux-auth-setup.md](headless-linux-auth-setup.md))。helper には bootstrap が Homebrew で導入する gh を絶対パスで指定する。PATH や作業ディレクトリの mise 設定に左右されず、gh が無ければ認証が明確に失敗する。gh を mise に一本化する作業は [#528](https://github.com/toku345/dotfiles/issues/528) で扱い、helper のパスもそこで切り替える。

```bash
for host in github.com gist.github.com; do
  git config --file ~/.config/git/config.local --unset-all "credential.https://$host.helper" 2>/dev/null
  git config --file ~/.config/git/config.local "credential.https://$host.helper" ''
  git config --file ~/.config/git/config.local --add "credential.https://$host.helper" '!/opt/homebrew/bin/gh auth git-credential'
done
git config --show-origin --get-regexp '^credential\.'   # helper が config.local からだけ読まれていること
```

設定の表示では認証まで確かめられない。`git credential fill` は helper が失敗しても askpass から資格情報を得ることがあるので、確認には使わない。github.com に対して解決される helper が指定の gh であることと、その gh が token を返すことを、token を表示せずに確認する。

```bash
git config --get-urlmatch credential.helper https://github.com   # !/opt/homebrew/bin/gh auth git-credential であること
printf 'protocol=https\nhost=github.com\n\n' | /opt/homebrew/bin/gh auth git-credential get | grep -c '^password='   # 1 なら成功
```

gh を直接呼ぶと、git の対応状況を判定できないため `this git version cannot mark the expiring token as non-cacheable` の警告が出る。git 経由の呼び出しでは出ない。

### Machine Setup

1. **New machine checklist**
   - Clone repository via HTTPS (`chezmoi init toku345`); authenticate pushes through the gh credential helper (see [GitHub CLI Token](#github-cli-token))
   - On macOS, keep SSH private keys in the 1Password SSH agent, not on disk (see [backup-restore.md](./backup-restore.md))
   - Decrypt `key.txt.age` to `~/key.txt`
   - Set permissions: `chmod 600 ~/key.txt`
   - Verify: `chezmoi diff` works
   - See [backup-restore.md](./backup-restore.md) for full setup

2. **Machine retirement**
   - Securely delete `~/key.txt`
   - Clear shell history if it contains passwords
   - Consider key rotation if machine was compromised

## Additional Resources

- [Age encryption tool](https://age-encryption.org/)
- [Chezmoi documentation](https://www.chezmoi.io/)
- [Backup and Restore Guide](./backup-restore.md)
- [GitHub Account Security Audit](./github-account-audit.md) - Account hardening + credential inventory runbook
- [AWS Credential Hardening](./aws-credential-hardening.md) - Remove static keys, migrate to short-lived (aws-vault / IAM Identity Center)
- [CLAUDE.md](../CLAUDE.md) - Repository overview
