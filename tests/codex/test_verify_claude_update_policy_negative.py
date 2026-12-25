#!/usr/bin/env python3
"""Negative tests for the Claude/Codex update policy and permission gate verifier."""

from __future__ import annotations

import copy
import importlib.util
import json
import pathlib
import subprocess
import sys
import tempfile
from types import ModuleType


REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
VERIFY_SCRIPT = REPO_ROOT / "tests" / "codex" / "verify_claude_update_policy.py"
SETTINGS = REPO_ROOT / "private_dot_claude" / "settings.json"

# The verifier's tuples are the pin itself, so the expected contents are spelled
# out here rather than derived from them. A suite that only generates one case
# per tuple entry is self-weakening: deleting an entry deletes its case along
# with it and stays green — exactly the surgical-cleanup drift the pin exists to
# catch. Duplicating the entries is the point, not a DRY violation to fix.
# This still does not make the pin unremovable: editing both the verifier tuple
# and this list removes an entry. It makes the removal a deliberate two-file
# edit rather than something a reformat or a merge resolution does silently.
EXPECTED_ASK_ENTRIES = {
    "mcp__claude_ai_Atlassian_Rovo__create*",
    "mcp__claude_ai_Atlassian_Rovo__transition*",
    "mcp__claude_ai_Atlassian_Rovo__addCommentToJiraIssue",
    "Bash(git push:*)",
    "Bash(git commit:*)",
    "Bash(git reset:*)",
    "Bash(git clean:*)",
    "Bash(rm:*)",
    "Bash(chezmoi apply:*)",
    "Bash(gh:*)",
}

EXPECTED_DENY_ENTRIES = {
    "Read(~/.aws/**)",
    "Read(~/.config/gcloud/**)",
    "Read(~/.config/gh/hosts.yml)",
    "Read(~/.docker/config.json)",
    "Read(~/.kube/config)",
    "Read(~/.netrc)",
    "Read(~/.npmrc)",
    "Read(~/.ssh/**)",
    "Read(~/.terraform.d/**)",
    "Edit(~/.local/state/gh-here/**)",
}

EXPECTED_FORBIDDEN_ALLOW_ENTRIES = {
    "Skill(commit-commands:commit-push-pr)",
    "Bash(codex exec:*)",
    "Bash(npm run:*)",
    "Bash(npm run *)",
    "Bash(yarn run:*)",
    "Bash(yarn run *)",
    "Bash(cargo run:*)",
    "Bash(cargo run *)",
    "Bash(npm test:*)",
    "Bash(npm test *)",
    "Bash(yarn test:*)",
    "Bash(yarn test *)",
    "Bash(cargo build:*)",
    "Bash(cargo build *)",
    "Bash(cargo test:*)",
    "Bash(cargo test *)",
    "Bash(cargo check:*)",
    "Bash(cargo check *)",
    "Bash(git fetch:*)",
    "Bash(git fetch *)",
    "Bash(chezmoi diff:*)",
    "Bash(chezmoi diff *)",
    "Bash(chezmoi status:*)",
    "Bash(chezmoi status *)",
    "Bash(chezmoi cat:*)",
    "Bash(chezmoi cat *)",
    "Bash(jq:*)",
    "Bash(jq *)",
    "Bash(tree:*)",
    "Bash(tree *)",
    "Bash(git diff:*)",
    "Bash(git diff *)",
    "Bash(git log:*)",
    "Bash(git log *)",
    "Bash(git show:*)",
    "Bash(git show *)",
    "Bash(git status:*)",
    "Bash(git status *)",
    "Bash(git blame:*)",
    "Bash(git blame *)",
}


EXPECTED_SANDBOX_EXCLUSIONS = {"gh-here *"}


def load_verifier() -> ModuleType:
    spec = importlib.util.spec_from_file_location("verify_claude_update_policy", VERIFY_SCRIPT)
    if spec is None or spec.loader is None:
        raise AssertionError("failed to load verify_claude_update_policy.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def assert_pin_contents(verifier: ModuleType) -> None:
    for name, expected in (
        ("REQUIRED_ASK_ENTRIES", EXPECTED_ASK_ENTRIES),
        ("REQUIRED_DENY_ENTRIES", EXPECTED_DENY_ENTRIES),
        ("FORBIDDEN_ALLOW_ENTRIES", EXPECTED_FORBIDDEN_ALLOW_ENTRIES),
        ("APPROVED_SANDBOX_EXCLUSIONS", EXPECTED_SANDBOX_EXCLUSIONS),
    ):
        actual = set(getattr(verifier, name))
        missing = sorted(expected - actual)
        extra = sorted(actual - expected)
        if missing or extra:
            raise AssertionError(f"{name} drifted: missing={missing!r} extra={extra!r}")


def all_failures(data: object, verifier: ModuleType) -> list[str]:
    return verifier.validate_update_policy(data) + verifier.validate_permission_gates(data)


def write_not_allowlisted(where: str, entry: str, granted: str) -> str:
    return (
        f'{where} entry "{entry}" grants {granted}, which is not allowlisted. '
        "Update ALLOWED_WRITE_GRANTS in tests/codex/verify_claude_update_policy.py "
        "if the addition is intentional"
    )


def assert_fails_closed(name: str, data: object, expected: str, verifier: ModuleType) -> None:
    failures = all_failures(data, verifier)
    if not failures:
        raise AssertionError(f"{name}: verifier unexpectedly passed")
    if expected not in failures:
        raise AssertionError(f"{name}: expected {expected!r}, got {failures!r}")


def main() -> None:
    verifier = load_verifier()
    assert_pin_contents(verifier)
    baseline = json.loads(SETTINGS.read_text(encoding="utf-8"))
    baseline_failures = all_failures(baseline, verifier)
    if baseline_failures:
        raise AssertionError(f"baseline verifier failed: {baseline_failures!r}")

    mutations = []

    data = copy.deepcopy(baseline)
    data["env"].pop("DISABLE_AUTOUPDATER")
    mutations.append(("missing updater kill switch", data, 'env.DISABLE_AUTOUPDATER must be "1"'))

    data = copy.deepcopy(baseline)
    data["env"]["FORCE_AUTOUPDATE_PLUGINS"] = "1"
    mutations.append(("plugin override enabled", data, "env.FORCE_AUTOUPDATE_PLUGINS must be absent"))

    data = copy.deepcopy(baseline)
    data["autoUpdatesChannel"] = "latest"
    mutations.append(("wrong update channel", data, 'autoUpdatesChannel must be "stable"'))

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {"openai-codex": {}}
    mutations.append(
        (
            "Codex marketplace reintroduced",
            data,
            "extraKnownMarketplaces.openai-codex must be absent",
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = []
    mutations.append(
        (
            "marketplaces not an object",
            data,
            "extraKnownMarketplaces must be an object",
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {"source": "github", "repo": "openai/codex-plugin-cc"},
            "autoUpdate": False,
        }
    }
    mutations.append(
        (
            "Codex plugin repo registered under another marketplace key",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {
                "source": "git",
                "url": "HTTPS://GitHub.com/OpenAI/codex-plugin-cc.git/",
            }
        }
    }
    mutations.append(
        (
            "Codex plugin git url registered",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {
                "source": "git",
                "url": "https://github.com/openai/codex-plugin-cc.git#v1",
            }
        }
    }
    mutations.append(
        (
            "Codex plugin git url with ref registered",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {
                "source": "git",
                "url": "https://github.com/openai//codex-plugin-cc",
            }
        }
    }
    mutations.append(
        (
            "Codex plugin git url with a double slash registered",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {
                "source": "url",
                "url": "https://raw.githubusercontent.com/openai/codex-plugin-cc/main/.claude-plugin/marketplace.json",
            }
        }
    }
    mutations.append(
        (
            "Codex plugin raw marketplace url registered",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {
        "codex-cc": {
            "source": {
                "source": "url",
                "url": "https://user@raw.githubusercontent.com/openai/codex-plugin-cc/main/.claude-plugin/marketplace.json",
            }
        }
    }
    mutations.append(
        (
            "Codex plugin raw marketplace url with userinfo registered",
            data,
            'extraKnownMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {"codex-cc": {"autoUpdate": False}}
    mutations.append(
        (
            "marketplace entry missing source",
            data,
            "extraKnownMarketplaces.codex-cc.source must be an object",
        )
    )

    data = copy.deepcopy(baseline)
    data["additionalMarketplaces"] = {
        "codex-cc": {"source": {"source": "github", "repo": "openai/codex-plugin-cc"}}
    }
    mutations.append(
        (
            "Codex plugin repo registered under additionalMarketplaces",
            data,
            'additionalMarketplaces must not register "openai/codex-plugin-cc"',
        )
    )

    data = copy.deepcopy(baseline)
    data["additionalMarketplaces"] = []
    mutations.append(
        (
            "additionalMarketplaces not an object",
            data,
            "additionalMarketplaces must be an object",
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {"codex-cc": []}
    mutations.append(
        (
            "marketplace entry not an object",
            data,
            "extraKnownMarketplaces.codex-cc must be an object",
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {"codex-cc": {"source": "git"}}
    mutations.append(
        (
            "marketplace source not an object",
            data,
            "extraKnownMarketplaces.codex-cc.source must be an object",
        )
    )

    data = copy.deepcopy(baseline)
    data["extraKnownMarketplaces"] = {"codex-cc": {"source": {"repo": 1}}}
    mutations.append(
        (
            "marketplace repo not a string",
            data,
            "extraKnownMarketplaces.codex-cc.source.repo must be a string",
        )
    )

    data = copy.deepcopy(baseline)
    data["enabledPlugins"]["codex@openai-codex"] = True
    mutations.append(
        (
            "Codex plugin reintroduced",
            data,
            "enabledPlugins must not contain Codex plugins",
        )
    )

    data = copy.deepcopy(baseline)
    data["enabledPlugins"]["codex@openai-codex"] = False
    mutations.append(
        (
            "disabled Codex plugin left in settings",
            data,
            "enabledPlugins must not contain Codex plugins",
        )
    )

    data = copy.deepcopy(baseline)
    data["enabledPlugins"]["codex@untrusted-marketplace"] = True
    mutations.append(
        (
            "untrusted Codex plugin enabled",
            data,
            "enabledPlugins must not contain Codex plugins",
        )
    )

    data = copy.deepcopy(baseline)
    data["sandbox"]["filesystem"]["allowWrite"].append(
        "~/.claude/plugins/data/codex-openai-codex"
    )
    mutations.append(
        (
            "allowWrite entry not allowlisted",
            data,
            write_not_allowlisted(
                "sandbox.filesystem.allowWrite",
                "~/.claude/plugins/data/codex-openai-codex",
                'home write ".claude/plugins/data/codex-openai-codex"',
            ),
        )
    )

    data = copy.deepcopy(baseline)
    data["sandbox"]["filesystem"]["allowWrite"] = "~/.claude/plugins/data/codex-openai-codex"
    mutations.append(
        (
            "allowWrite not an array",
            data,
            "sandbox.filesystem.allowWrite must be an array",
        )
    )

    data = copy.deepcopy(baseline)
    data["sandbox"]["filesystem"]["allowWrite"].append(1)
    mutations.append(
        (
            "allowWrite entry not a string",
            data,
            "sandbox.filesystem.allowWrite entries must be strings",
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["allow"].append("Edit")
    mutations.append(
        (
            "bare Edit grants any write",
            data,
            write_not_allowlisted("permissions.allow", "Edit", "any write"),
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["allow"].append("Edit(/tmp)")
    mutations.append(
        (
            "Edit(/tmp) is settings-relative, not absolute /tmp",
            data,
            write_not_allowlisted(
                "permissions.allow",
                "Edit(/tmp)",
                'settings write "tmp"',
            ),
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["allow"].append("Edit(//tmp)")
    mutations.append(
        (
            "Edit(//tmp) is a different kind",
            data,
            write_not_allowlisted(
                "permissions.allow",
                "Edit(//tmp)",
                'absolute write "/tmp"',
            ),
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["additionalDirectories"] = ["/etc"]
    mutations.append(
        (
            "additionalDirectories entry not allowlisted",
            data,
            write_not_allowlisted(
                "permissions.additionalDirectories",
                "/etc",
                'absolute write "/etc"',
            ),
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["additionalDirectories"] = ["/tmp"]
    mutations.append(
        (
            "additionalDirectories /tmp is a different kind",
            data,
            write_not_allowlisted(
                "permissions.additionalDirectories",
                "/tmp",
                'absolute write "/tmp"',
            ),
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["additionalDirectories"] = "/tmp"
    mutations.append(
        (
            "additionalDirectories not an array",
            data,
            "permissions.additionalDirectories must be an array",
        )
    )

    data = copy.deepcopy(baseline)
    data["permissions"]["additionalDirectories"] = [1]
    mutations.append(
        (
            "additionalDirectories entry not a string",
            data,
            "permissions.additionalDirectories entries must be strings",
        )
    )

    data = copy.deepcopy(baseline)
    data["sandbox"].pop("filesystem")
    mutations.append(
        (
            "sandbox filesystem removed",
            data,
            "sandbox.filesystem must be an object",
        )
    )

    # Generating one case per tuple entry is safe here because
    # assert_pin_contents already pinned the tuples themselves; a deleted entry
    # fails there before its case can quietly disappear from this loop.
    for entry in verifier.REQUIRED_ASK_ENTRIES:
        data = copy.deepcopy(baseline)
        data["permissions"]["ask"].remove(entry)
        mutations.append(
            (
                f"required ask entry removed: {entry}",
                data,
                f'permissions.ask must contain "{entry}"',
            )
        )

    for entry in verifier.REQUIRED_DENY_ENTRIES:
        data = copy.deepcopy(baseline)
        data["permissions"]["deny"].remove(entry)
        mutations.append(
            (
                f"required deny entry removed: {entry}",
                data,
                f'permissions.deny must contain "{entry}"',
            )
        )

    data = copy.deepcopy(baseline)
    data.pop("permissions")
    mutations.append(("permissions block removed", data, "permissions must be an object"))

    data = copy.deepcopy(baseline)
    data["permissions"]["ask"] = "Bash(git push:*)"
    mutations.append(("ask rules not an array", data, "permissions.ask must be an array"))

    data = copy.deepcopy(baseline)
    data["permissions"].pop("deny")
    mutations.append(("deny rules removed", data, "permissions.deny must be an array"))

    for entry in verifier.FORBIDDEN_ALLOW_ENTRIES:
        data = copy.deepcopy(baseline)
        data["permissions"]["allow"].append(entry)
        mutations.append(
            (
                f"classifier-skipping allow rule reintroduced: {entry}",
                data,
                f'permissions.allow must not contain "{entry}"',
            )
        )

    data = copy.deepcopy(baseline)
    data["permissions"]["defaultMode"] = "bypassPermissions"
    mutations.append(
        (
            "ask entries neutralized by a bypass default mode",
            data,
            'permissions.defaultMode must not be "bypassPermissions"',
        )
    )

    # Pin the exact list, not merely wildcard syntax: neither old ineffective
    # bare entries nor broader or unreviewed escapes may be added.
    approved = baseline["sandbox"]["excludedCommands"]
    for excluded in (
        [], approved + ["gh *"], approved + ["gh pr view *"], approved + ["gh api *"],
        approved + ["gh pr merge *"],
        ["gh"], ["gh *"], ["gh:*"], ["gh pr view *"],
        ["docker"], ["codex"], ["gh *", "docker"],
        ["*"], [1], "gh *", None,
    ):
        data = copy.deepcopy(baseline)
        data["sandbox"]["excludedCommands"] = excluded
        mutations.append(
            (f"unapproved sandbox exclusions: {excluded!r}", data,
             "sandbox.excludedCommands must equal APPROVED_SANDBOX_EXCLUSIONS")
        )
    for pattern in sorted(EXPECTED_SANDBOX_EXCLUSIONS):
        data = copy.deepcopy(baseline)
        data["permissions"]["allow"].remove(f"Bash({pattern.removesuffix(' *')}:*)")
        mutations.append(
            (f"sandbox exclusion without its allow entry: {pattern}", data,
             f'permissions.allow must cover sandbox exclusion "{pattern}"')
        )
    for entry in (
        "Bash(gh:*)", "Bash(gh *)", "Bash(gh)", "Bash(gh*)", "Bash(gh pr view:*)", "Bash(gh search *)",
        "Bash(gh-pr-review-comments:*)", "Bash(gh-pr-review-comments *)",
    ):
        data = copy.deepcopy(baseline)
        data["permissions"]["allow"].append(entry)
        mutations.append(
            (f"unprompted gh read outside gh-here: {entry}", data,
             f'permissions.allow must not contain "{entry}": use gh-here')
        )

    hook_message = (
        "hooks.SessionStart must run $HOME/.claude/hooks/pin-gh-repo.sh once, "
        'with matcher "startup|resume|clear"'
    )
    for name, change in (
        ("hooks block removed", lambda data: data.pop("hooks")),
        ("SessionStart removed", lambda data: data["hooks"].pop("SessionStart")),
        ("SessionStart not an array", lambda data: data["hooks"].update(SessionStart="x")),
        ("matcher removed", lambda data: data["hooks"]["SessionStart"][0].pop("matcher")),
        ("matcher widened to compact", lambda data: data["hooks"]["SessionStart"][0].update(
            matcher="startup|resume|clear|compact")),
        ("another script", lambda data: data["hooks"]["SessionStart"][0]["hooks"][0].update(
            command="true")),
        ("script not run", lambda data: data["hooks"]["SessionStart"][0]["hooks"][0].update(
            command='true "$HOME/.claude/hooks/pin-gh-repo.sh" || true')),
        ("hook registered twice", lambda data: data["hooks"]["SessionStart"].append(
            copy.deepcopy(data["hooks"]["SessionStart"][0]))),
    ):
        data = copy.deepcopy(baseline)
        change(data)
        mutations.append((f"gh-here pin hook: {name}", data, hook_message))

    data = copy.deepcopy(baseline)
    data["sandbox"].pop("excludedCommands")
    mutations.append(
        ("exclusion policy removed", data,
         "sandbox.excludedCommands must equal APPROVED_SANDBOX_EXCLUSIONS")
    )
    for sandbox in (None, [], "sandbox"):
        data = copy.deepcopy(baseline)
        data["sandbox"] = sandbox
        mutations.append(("invalid sandbox block", data, "sandbox must be an object"))
    data = copy.deepcopy(baseline)
    data.pop("sandbox")
    mutations.append(("sandbox block removed", data, "sandbox must be an object"))

    # Structural deny invariants (Issue #303). Each case appends a rule that
    # looks like protection and is not: a bare name only guards the cwd (and
    # breaks chezmoi apply / git status via the sandbox merge, Issue #212), a
    # single-slash path resolves against the settings source rather than the
    # filesystem root, and a Write(path) rule is accepted but never consulted.
    anchor_message = (
        'permissions.deny entry "{entry}" must be anchored with "~/" or "//": '
        "a bare or single-slash path is resolved relative to the cwd or the "
        "settings source, not the filesystem root"
    )
    for entry in ("Read(.env)", "Edit(secrets/**)", "Read(/etc/passwd)"):
        data = copy.deepcopy(baseline)
        data["permissions"]["deny"].append(entry)
        mutations.append(
            (
                f"unanchored deny path rule added: {entry}",
                data,
                anchor_message.format(entry=entry),
            )
        )

    # One case per dead tool, spelled out rather than read from the verifier's
    # frozenset, for the same self-weakening reason as the EXPECTED_* literals.
    for tool in ("Write", "NotebookEdit", "MultiEdit", "Glob"):
        entry = f"{tool}(~/.aws/**)"
        data = copy.deepcopy(baseline)
        data["permissions"]["deny"].append(entry)
        mutations.append(
            (
                f"dead {tool}(path) deny rule added",
                data,
                f'permissions.deny must not contain "{entry}": {tool}(path) rules are '
                "never consulted by Claude Code, use Edit(path) or Read(path)",
            )
        )

    data = copy.deepcopy(baseline)
    data["permissions"]["deny"].append("Read(~/.aws/**")
    mutations.append(
        (
            "malformed path rule added",
            data,
            'permissions.deny entry "Read(~/.aws/**" is not a well-formed Tool(spec) rule',
        )
    )

    # Tool-level denies carry no path and must stay legal: the real settings
    # already deny NotebookEdit this way, and a false positive here would push
    # people toward the dead NotebookEdit(path) form the check above rejects.
    # A "//"-anchored absolute path is the other legal form the real settings
    # do not use, so it is asserted here to keep the "//" prefix from drifting.
    for entry in ("Write", "Read(//etc/hosts)", "Edit(//etc/hosts)"):
        data = copy.deepcopy(baseline)
        data["permissions"]["deny"].append(entry)
        failures = all_failures(data, verifier)
        if failures:
            raise AssertionError(f"legal deny entry {entry!r} rejected: {failures!r}")

    data = copy.deepcopy(baseline)
    data["permissions"]["allow"].extend(
        ["edit(/tmp)", "Read(//tmp)", "Write(/tmp)", "Bash(echo:*)"]
    )
    failures = all_failures(data, verifier)
    if failures:
        raise AssertionError(f"non-Edit allow rules rejected: {failures!r}")

    data = copy.deepcopy(baseline)
    data["sandbox"]["filesystem"]["allowWrite"].append("//tmp")
    failures = all_failures(data, verifier)
    if failures:
        raise AssertionError(f"sandbox //tmp rejected: {failures!r}")

    for name, data, expected in mutations:
        assert_fails_closed(name, data, expected, verifier)

    with tempfile.TemporaryDirectory() as tmpdir:
        settings = pathlib.Path(tmpdir) / "settings.json"
        data = copy.deepcopy(baseline)
        data["autoUpdatesChannel"] = "latest"
        settings.write_text(json.dumps(data), encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(VERIFY_SCRIPT), "--settings", str(settings)],
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 1:
            raise AssertionError(
                f"CLI negative test: expected exit 1, got {result.returncode}; "
                f"stdout={result.stdout!r} stderr={result.stderr!r}"
            )
        if 'ERROR: autoUpdatesChannel must be "stable"' not in result.stderr:
            raise AssertionError(f"CLI negative test: unexpected stderr {result.stderr!r}")

        # Pins main()'s composition, not just the validator. Every in-process
        # case above calls validate_permission_gates directly, so dropping the
        # call from main() would leave them green while the CI step — which
        # runs the verifier against the real, compliant settings.json — also
        # stays green. Only a permission failure seen through the CLI catches
        # that de-wiring.
        data = copy.deepcopy(baseline)
        data["permissions"]["ask"].remove("Bash(git push:*)")
        settings.write_text(json.dumps(data), encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(VERIFY_SCRIPT), "--settings", str(settings)],
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 1:
            raise AssertionError(
                f"CLI permission gate test: expected exit 1, got {result.returncode}; "
                f"stdout={result.stdout!r} stderr={result.stderr!r}"
            )
        if 'ERROR: permissions.ask must contain "Bash(git push:*)"' not in result.stderr:
            raise AssertionError(f"CLI permission gate test: unexpected stderr {result.stderr!r}")

        data = copy.deepcopy(baseline)
        data["sandbox"]["excludedCommands"] = ["gh *"]
        settings.write_text(json.dumps(data), encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(VERIFY_SCRIPT), "--settings", str(settings)],
            text=True, capture_output=True, check=False,
        )
        if result.returncode != 1 or (
            "ERROR: sandbox.excludedCommands must equal APPROVED_SANDBOX_EXCLUSIONS" not in result.stderr
        ):
            raise AssertionError(
                f"CLI sandbox policy test: exit={result.returncode}; "
                f"stdout={result.stdout!r} stderr={result.stderr!r}"
            )

        missing_settings = pathlib.Path(tmpdir) / "missing-settings.json"
        result = subprocess.run(
            [sys.executable, str(VERIFY_SCRIPT), "--settings", str(missing_settings)],
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 2:
            raise AssertionError(
                f"CLI missing file test: expected exit 2, got {result.returncode}; "
                f"stdout={result.stdout!r} stderr={result.stderr!r}"
            )
        if "Traceback" in result.stderr or "ERROR: unable to read " not in result.stderr:
            raise AssertionError(f"CLI missing file test: unexpected stderr {result.stderr!r}")

        settings.write_text("{bad json", encoding="utf-8")
        result = subprocess.run(
            [sys.executable, str(VERIFY_SCRIPT), "--settings", str(settings)],
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 2:
            raise AssertionError(
                f"CLI malformed JSON test: expected exit 2, got {result.returncode}; "
                f"stdout={result.stdout!r} stderr={result.stderr!r}"
            )
        if "Traceback" in result.stderr or "ERROR: invalid JSON in " not in result.stderr:
            raise AssertionError(f"CLI malformed JSON test: unexpected stderr {result.stderr!r}")

    print("OK: Claude/Codex update policy and permission gate negative tests passed")


if __name__ == "__main__":
    main()
