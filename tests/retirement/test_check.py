#!/usr/bin/env python3
"""Behavior of scripts/retirement/check.py."""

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


def run_check(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CHECK), *args],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )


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
        commands = project / ".claude/commands"
        commands.mkdir(parents=True)
        (project / ".claude/settings.json").write_text('{"hooks":".agents/skills/agmsg"}\n')
        (commands / "who.md").write_text("scripts/whoami.sh\n")
        decoy = self.base / "decoy"
        (decoy / ".claude").mkdir(parents=True)
        (decoy / ".claude/settings.json").write_text(".agents/skills/agmsg\n")
        (teams / "config.json").write_text(
            json.dumps(
                {
                    "agents": [
                        {"type": "claude-code", "project": str(project)},
                        {"type": "codex", "project": str(decoy)},
                    ]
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
            f"agmsg\tregistered_project_contains\t{project / '.claude/settings.json'}\t.agents/skills/agmsg",
            lines,
        )
        self.assertIn(
            f"agmsg\tregistered_project_contains\t{commands / 'who.md'}\tscripts/whoami.sh",
            lines,
        )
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

    def test_dangling_symlink_and_linked_command_dir_are_remnants(self) -> None:
        link = self.home / ".claude/commands/agmsg.md"
        link.parent.mkdir(parents=True)
        link.symlink_to(self.base / "missing-target")
        real = self.base / "real-commands"
        real.mkdir()
        (real / "who.md").write_text("scripts/whoami.sh\n")
        project = self.base / "project"
        (project / ".claude").mkdir(parents=True)
        (project / ".claude/commands").symlink_to(real, target_is_directory=True)
        teams = self.home / ".agents/skills/agmsg/teams/alpha"
        teams.mkdir(parents=True)
        (teams / "config.json").write_text(
            json.dumps({"agents": [{"type": "claude-code", "project": str(project)}]})
        )
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(f"agmsg\texists\t{link}", proc.stdout.splitlines())
        self.assertIn(
            f"agmsg\tregistered_project_contains\t{project / '.claude/commands/who.md'}\tscripts/whoami.sh",
            proc.stdout.splitlines(),
        )

    def test_malformed_list_exits_2(self) -> None:
        self.list.write_text("not = toml =\n")
        proc = run_check(self.base, "remnants", "--home", str(self.home), "--list", str(self.list))
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(proc.stdout, "")


class RemovedTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "repo"
        init_repo(self.repo)
        shutil.copy(SHIPPED_IGNORE, self.repo / ".chezmoiignore")

    def _seed(self) -> None:
        files = {
            "docs/readme.md": "doc\n",
            ".github/workflows/ci.yml": "name: x\n",
            "scripts/retirement/check.py": "print('no')\n",
            "foo/__pycache__/x.pyc": "pyc\n",
            "private_dot_config/ghostty/config": "theme\n",
            ".chezmoiscripts/run_once_after_setup-example.sh": "echo example\n",
            ".chezmoiscripts/check-codex-fugu-static-conflicts.sh": "echo fugu\n",
            "dot_bashrc": "echo bash\n",
            "private_dot_claude/not-deleted.txt": "stay\n",
        }
        for name, body in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body)
        self.base_rev = commit_all(self.repo, "base")

    def test_unlisted_managed_deletions_fail(self) -> None:
        self._seed()
        self._delete_seed_files()
        head = commit_all(self.repo, "delete")
        listed = self.repo.parent / "listed.toml"
        listed.write_text(
            "[[tool]]\nid = \"placeholder\"\nissue = 1\n"
            "removed = [\"private_dot_claude/not-deleted.txt\"]\n"
            "[[tool.checks]]\nkind = \"exists\"\npath = \"~/.placeholder\"\n"
        )
        proc = run_check(self.repo, "removed", self.base_rev, head, "--list", str(listed))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertEqual(
            proc.stdout,
            "\n".join(
                [
                    "missing\t.chezmoiscripts/check-codex-fugu-static-conflicts.sh",
                    "missing\t.chezmoiscripts/run_once_after_setup-example.sh",
                    "missing\tdot_bashrc",
                    "missing\tprivate_dot_config/ghostty/config",
                    "",
                ]
            ),
        )

    def test_listing_the_same_deletions_passes(self) -> None:
        self._seed()
        self._delete_seed_files()
        head = commit_all(self.repo, "delete")
        listed = self.repo.parent / "listed.toml"
        listed.write_text(
            """
[[tool]]
id = "example"
issue = 1
removed = [
  ".chezmoiscripts/check-codex-fugu-static-conflicts.sh",
  ".chezmoiscripts/run_once_after_setup-example.sh",
  "dot_bashrc",
  "private_dot_config/ghostty/config",
]
[[tool.checks]]
kind = "exists"
path = "~/.example"
"""
        )
        proc = run_check(self.repo, "removed", self.base_rev, head, "--list", str(listed))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_shipped_list_covers_agmsg_and_codex_plugin_cc(self) -> None:
        for name in (
            ".chezmoiscripts/run_after_setup-agmsg.sh",
            ".chezmoiscripts/run_once_after_setup-codex-plugin.sh",
            "docs/note.md",
        ):
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("gone\n")
        base = commit_all(self.repo, "base")
        for name in (
            ".chezmoiscripts/run_after_setup-agmsg.sh",
            ".chezmoiscripts/run_once_after_setup-codex-plugin.sh",
            "docs/note.md",
        ):
            (self.repo / name).unlink()
        head = commit_all(self.repo, "delete")
        proc = run_check(self.repo, "removed", base, head, "--list", str(SHIPPED_LIST))
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    def test_rename_is_not_a_removal(self) -> None:
        path = self.repo / "private_dot_config/ghostty/config"
        path.parent.mkdir(parents=True)
        path.write_text("theme\n")
        base = commit_all(self.repo, "base")
        git(self.repo, "mv", "private_dot_config/ghostty/config", "private_dot_config/ghostty/config.new")
        head = commit_all(self.repo, "rename")
        listed = self.repo.parent / "listed.toml"
        listed.write_text(
            "[[tool]]\nid = \"placeholder\"\nissue = 1\n"
            "removed = [\"private_dot_claude/not-deleted.txt\"]\n"
            "[[tool.checks]]\nkind = \"exists\"\npath = \"~/.placeholder\"\n"
        )
        proc = run_check(self.repo, "removed", base, head, "--list", str(listed))
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    def test_zero_base_passes(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo\n")
        commit_all(self.repo, "base")
        proc = run_check(
            self.repo,
            "removed",
            "0" * 40,
            "HEAD",
            "--list",
            str(SHIPPED_LIST),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def _delete_seed_files(self) -> None:
        for name in (
            "docs/readme.md",
            ".github/workflows/ci.yml",
            "scripts/retirement/check.py",
            "foo/__pycache__/x.pyc",
            "private_dot_config/ghostty/config",
            ".chezmoiscripts/run_once_after_setup-example.sh",
            ".chezmoiscripts/check-codex-fugu-static-conflicts.sh",
            "dot_bashrc",
        ):
            (self.repo / name).unlink()


if __name__ == "__main__":
    unittest.main()
