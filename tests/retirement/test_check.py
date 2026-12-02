#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "scripts/retirement/check.py"
SHIPPED_LIST = ROOT / "scripts/retirement/retired.toml"
SHIPPED_IGNORE = ROOT / ".chezmoiignore"


def run_check(
    repo: Path, *args: str, env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CHECK), *args],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
        env=env,
    )


needs_chezmoi = unittest.skipUnless(shutil.which("chezmoi"), "chezmoi is not on PATH")


def git(repo: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise AssertionError(proc.stderr)
    return proc.stdout.strip()


def init_repo(repo: Path) -> None:
    repo.mkdir(parents=True)
    git(repo, "init", "-b", "main")
    git(repo, "config", "user.email", "test@example.com")
    git(repo, "config", "user.name", "retirement-test")


def commit_all(repo: Path, message: str) -> str:
    git(repo, "add", "-A")
    git(repo, "commit", "-m", message)
    return git(repo, "rev-parse", "HEAD")


def snapshot(root: Path) -> list[tuple[str, str, int, str]]:
    rows: list[tuple[str, str, int, str]] = []
    for path in sorted(root.rglob("*")):
        stat = path.lstat()
        if path.is_symlink():
            kind = "link"
            body = os.readlink(path)
        elif path.is_dir():
            kind = "dir"
            body = ""
        else:
            kind = "file"
            body = hashlib.sha256(path.read_bytes()).hexdigest()
        rows.append((str(path.relative_to(root)), kind, stat.st_mode, body))
    return rows


class RemnantTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.home = self.base / "home"
        self.home.mkdir()
        self.list = self.base / "retired.toml"
        shutil.copy(SHIPPED_LIST, self.list)

    def test_clean_home_is_quiet(self) -> None:
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_planted_remnants_are_stable_and_read_only(self) -> None:
        skill = self.home / ".agents/skills/agmsg"
        teams = skill / "teams/alpha"
        teams.mkdir(parents=True)
        project = self.base / "project"
        (project / ".claude").mkdir(parents=True)
        hook = "skills/agmsg/scripts/check-inbox.sh"
        (project / ".claude/settings.local.json").write_text(hook + "\n")
        (project / ".claude/commands").mkdir()
        (project / ".claude/commands/deploy.md").write_text("Run scripts/whoami.sh from the release toolkit.\n")
        codex_project = self.base / "codex-project"
        (codex_project / ".codex").mkdir(parents=True)
        (codex_project / ".codex/hooks.json").write_text(hook + "\n")
        decoy = self.base / "decoy"
        (decoy / ".claude").mkdir(parents=True)
        (decoy / ".claude/settings.local.json").write_text(hook + "\n")
        (decoy / ".codex").mkdir()
        (decoy / ".codex/hooks.json").write_text(hook + "\n")
        (teams / "config.json").write_text(
            json.dumps(
                {
                    "agents": {
                        "cc": {
                            "registrations": [
                                {"type": "claude-code", "project": str(project)},
                            ]
                        },
                        "cx": {
                            "registrations": [
                                {"type": "codex", "project": str(codex_project)},
                            ]
                        },
                    }
                }
            )
        )
        (self.home / ".claude/commands").mkdir(parents=True)
        (self.home / ".claude/commands/agmsg.md").write_text("command\n")
        codex = self.home / ".codex"
        codex.mkdir()
        db = self.home / ".agents/skills/agmsg/db"
        (codex / "config.toml").write_text(f'writable_roots = ["{db}"]\n')
        shim = self.home / ".agents/bin"
        shim.mkdir()
        (shim / "sqlite3").write_text("#!/bin/sh\n# sqlite3 compatibility shim for agmsg\n")
        data = self.home / ".claude/plugins/data/codex-openai-codex"
        data.mkdir(parents=True)
        (data / "state").write_text("x\n")
        plugins = self.home / ".claude/plugins"
        (plugins / "installed_plugins.json").write_text('{"codex@openai-codex": true}\n')
        (plugins / "known_marketplaces.json").write_text('{"repo": "openai/codex-plugin-cc"}\n')
        (self.home / ".claude/agents").mkdir()
        (self.home / ".claude/agents/adversarial-reviewer.md").write_text("keep\n")

        before = snapshot(self.base)
        args = ["remnants", "--home", str(self.home), "--list", str(self.list)]
        first = run_check(self.base, *args)
        second = run_check(self.base, *args)
        self.assertEqual(first.returncode, 1, first.stderr)
        self.assertEqual(second.returncode, 1)
        self.assertEqual(first.stdout, second.stdout)
        self.assertEqual(snapshot(self.base), before)

        lines = first.stdout.splitlines()
        self.assertIn(f"agmsg\texists\t{skill}", lines)
        self.assertIn(f"agmsg\texists\t{self.home / '.claude/commands/agmsg.md'}", lines)
        self.assertIn(f"agmsg\tcontains\t{codex / 'config.toml'}\t{db}", lines)
        self.assertIn(
            f"agmsg\tcontains\t{shim / 'sqlite3'}\tsqlite3 compatibility shim for agmsg",
            lines,
        )
        self.assertIn(
            f"agmsg\tregistered_project_contains\t{project / '.claude/settings.local.json'}\tskills/agmsg/scripts/check-inbox.sh",
            lines,
        )
        self.assertIn(
            f"agmsg\tregistered_project_contains\t{codex_project / '.codex/hooks.json'}\tskills/agmsg/scripts/check-inbox.sh",
            lines,
        )
        self.assertNotIn("whoami.sh", first.stdout)
        self.assertNotIn(str(decoy), first.stdout)
        self.assertIn(f"codex-plugin-cc\texists\t{data}", lines)
        self.assertIn(
            f"codex-plugin-cc\tcontains\t{plugins / 'installed_plugins.json'}\tcodex@openai-codex",
            lines,
        )
        self.assertIn(
            f"codex-plugin-cc\tcontains\t{plugins / 'known_marketplaces.json'}\topenai/codex-plugin-cc",
            lines,
        )
        self.assertNotIn("adversarial-reviewer", first.stdout)

    def test_dangling_symlink_is_a_remnant(self) -> None:
        link = self.home / ".claude/commands/agmsg.md"
        link.parent.mkdir(parents=True)
        link.symlink_to(self.base / "missing-target")
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(f"agmsg\texists\t{link}", proc.stdout.splitlines())

    def test_unrelated_text_is_not_a_remnant(self) -> None:
        codex = self.home / ".codex"
        codex.mkdir()
        (codex / "config.toml").write_text(
            'writable_roots = ["~/.agents/skills/agmsg/runtime"]\n'
        )
        plugins = self.home / ".claude/plugins"
        plugins.mkdir(parents=True)
        (plugins / "installed_plugins.json").write_text('{"codex@openai-codex-mirror": true}\n')
        (plugins / "known_marketplaces.json").write_text('{"repo": "openai/codex-plugin-cc-docs"}\n')
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_missing_team_config_is_reported(self) -> None:
        beta = self.home / ".agents/skills/agmsg/teams/beta"
        beta.mkdir(parents=True)
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(f"agmsg\tmissing_config\t{beta}", proc.stdout.splitlines())

    def test_relative_parent_is_rejected(self) -> None:
        self.list.write_text(
            "\n".join(
                [
                    "[[tool]]",
                    'id = "agmsg"',
                    "issue = 502",
                    'removed = [".chezmoiscripts/run_after_setup-agmsg.sh"]',
                    "[[tool.checks]]",
                    'kind = "registered_project_contains"',
                    'teams = "~/.agents/skills/agmsg/teams"',
                    'agent_type = "claude-code"',
                    'relative = "../outside"',
                    'text = "skills/agmsg/scripts/check-inbox.sh"',
                    "",
                ]
            )
        )
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 2, proc.stdout)
        self.assertEqual(proc.stdout, "")

    def test_malformed_list_exits_2(self) -> None:
        self.list.write_text("not = toml =\n")
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(proc.stdout, "")


class GateTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "repo"
        init_repo(self.repo)
        shutil.copy(SHIPPED_IGNORE, self.repo / ".chezmoiignore")
        (self.repo / ".chezmoiremove").write_text("")

    def _gate(self, base: str, head: str) -> subprocess.CompletedProcess[str]:
        return run_check(self.repo, "gate", base, head)

    @needs_chezmoi
    def test_deleted_target_without_chezmoiremove_fails(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        (self.repo / "docs/readme.md").parent.mkdir()
        (self.repo / "docs/readme.md").write_text("doc\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        (self.repo / "docs/readme.md").unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertEqual(proc.stdout, "missing\t.bashrc\n")

    @needs_chezmoi
    def test_deleted_target_listed_in_chezmoiremove_passes(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        (self.repo / ".chezmoiremove").write_text(".bashrc\n")
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_chezmoiremove_glob_covers_the_target(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        (self.repo / ".chezmoiremove").write_text(".bash*\n")
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_deleted_script_has_no_home_target(self) -> None:
        path = self.repo / ".chezmoiscripts/run_once_after_setup-example.sh"
        path.parent.mkdir()
        path.write_text("echo example\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_deletion_managed_at_merge_base_is_missing_when_base_tip_ignores_it(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        commit_all(self.repo, "branch point")
        git(self.repo, "checkout", "-b", "pr")
        path.unlink()
        head = commit_all(self.repo, "delete bashrc")
        git(self.repo, "checkout", "main")
        ignore = self.repo / ".chezmoiignore"
        ignore.write_text(ignore.read_text() + "\n.bashrc\n")
        base_tip = commit_all(self.repo, "ignore bashrc on main")
        proc = self._gate(base_tip, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "missing\t.bashrc\n")

    def test_gate_exits_2_when_base_is_missing(self) -> None:
        (self.repo / "dot_bashrc").write_text("echo\n")
        head = commit_all(self.repo, "base")
        missing = "0123456789abcdef0123456789abcdef01234567"
        proc = self._gate(missing, head)
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_gate_exits_2_when_chezmoi_is_missing(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        path_dir = self.repo.parent / "bin"
        path_dir.mkdir()
        for name in ("git", "tar"):
            binary = shutil.which(name)
            if binary is None:
                self.fail(f"{name} is not on PATH")
            (path_dir / name).symlink_to(binary)
        env = os.environ.copy()
        env["PATH"] = str(path_dir)
        proc = run_check(self.repo, "gate", base, head, env=env)
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertEqual(proc.stdout, "")
        self.assertIn("chezmoi", proc.stderr)

    def test_zero_base_passes(self) -> None:
        (self.repo / "dot_bashrc").write_text("echo\n")
        commit_all(self.repo, "base")
        proc = self._gate("0" * 40, "HEAD")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")


if __name__ == "__main__":
    unittest.main()
