#!/usr/bin/env python3

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "scripts/retirement/check.py"
SHIPPED_IGNORE = ROOT / ".chezmoiignore"
needs_chezmoi = unittest.skipUnless(shutil.which("chezmoi"), "chezmoi is not on PATH")


def run_check(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CHECK), *args],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )


def git(repo: Path, *args: str) -> str:
    proc = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, check=False)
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


class RemnantTests(unittest.TestCase):
    def test_clean_home_is_quiet(self) -> None:
        home = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        proc = run_check(home, "remnants", "--home", str(home))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_planted_remnants_are_reported(self) -> None:
        base = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        home = base / "home"
        skill = home / ".agents/skills/agmsg"
        (skill / "teams/alpha").mkdir(parents=True)
        project = base / "project"
        (project / ".claude").mkdir(parents=True)
        hook = project / ".claude/settings.local.json"
        hook.write_text("skills/agmsg/scripts/check-inbox.sh\n")
        (skill / "teams/alpha/config.json").write_text(
            json.dumps({"agents": {"cc": {"registrations": [{"type": "claude-code", "project": str(project)}]}}})
        )
        codex = home / ".codex"
        codex.mkdir(parents=True)
        (codex / "config.toml").write_text('writable_roots = ["~/.agents/skills/agmsg/db"]\n')
        proc = run_check(base, "remnants", "--home", str(home))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        lines = proc.stdout.splitlines()
        self.assertIn(f"agmsg\texists\t{skill}", lines)
        self.assertIn(f"agmsg\tcontains\t{codex / 'config.toml'}\t/.agents/skills/agmsg/db", lines)
        self.assertIn(f"agmsg\tcontains\t{hook}\tskills/agmsg/scripts/check-inbox.sh", lines)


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
        base = commit_all(self.repo, "base")
        path.unlink()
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

    @needs_chezmoi
    def test_rename_keeping_the_target_passes(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        (self.repo / "dot_bashrc.tmpl").write_text("echo bash\n")
        head = commit_all(self.repo, "rename")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_ignored_target_passes_without_chezmoiremove(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        ignore = self.repo / ".chezmoiignore"
        ignore.write_text(ignore.read_text() + "\n.bashrc\n")
        head = commit_all(self.repo, "ignore on delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_darwin_only_deletion_is_still_missing(self) -> None:
        path = self.repo / "private_dot_config/ghostty/config"
        path.parent.mkdir(parents=True)
        path.write_text("theme\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertEqual(proc.stdout, "missing\t.config/ghostty/config\n")

    @needs_chezmoi
    def test_encrypted_target_drops_age_suffix(self) -> None:
        path = self.repo / "encrypted_dot_plain.txt.age"
        path.write_text("age-ciphertext\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "missing\t.plain.txt\n")

    @needs_chezmoi
    def test_fugu_managed_when_enabled_is_missing(self) -> None:
        path = self.repo / "private_dot_codex-fugu/config.toml"
        path.parent.mkdir(parents=True)
        path.write_text("x\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "missing\t.codex-fugu/config.toml\n")

    @needs_chezmoi
    def test_exact_directory_child_passes(self) -> None:
        path = self.repo / "exact_dot_bin/tool"
        path.parent.mkdir(parents=True)
        path.write_text("echo\n")
        (self.repo / "exact_dot_bin/keep").write_text("stay\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete child")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    def test_gate_exits_2_when_base_is_missing(self) -> None:
        (self.repo / "dot_bashrc").write_text("echo\n")
        head = commit_all(self.repo, "base")
        proc = self._gate("0123456789abcdef0123456789abcdef01234567", head)
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_zero_base_passes(self) -> None:
        (self.repo / "dot_bashrc").write_text("echo\n")
        commit_all(self.repo, "base")
        proc = self._gate("0" * 40, "HEAD")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, "")
