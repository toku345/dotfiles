#!/usr/bin/env python3

from __future__ import annotations

import json
import re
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


def expect(path: str, oss: tuple[str, ...] = ("darwin", "linux"), fugu: tuple[bool, ...] = (False, True), vpn: tuple[bool, ...] = (False, True)) -> str:
    lines = [
        f"missing\t{os_name}\tcodexFugu={str(flag).lower()},vpn_check={str(check).lower()}\t{path}"
        for os_name in oss
        for flag in fugu
        for check in vpn
    ]
    return "".join(f"{line}\n" for line in sorted(lines))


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

    def test_unreadable_team_config_is_reported(self) -> None:
        base = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        home = base / "home"
        config = home / ".agents/skills/agmsg/teams/alpha/config.json"
        config.parent.mkdir(parents=True)
        config.write_text("{")
        proc = run_check(base, "remnants", "--home", str(home))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertEqual(proc.stdout, f"agmsg\texists\t{home / '.agents/skills/agmsg'}\n")
        lines = proc.stderr.splitlines()
        self.assertEqual(len(lines), 1)
        self.assertTrue(lines[0].startswith(f"{config}: "), lines[0])

    def test_unrelated_text_is_not_a_remnant(self) -> None:
        base = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        home = base / "home"
        codex = home / ".codex"
        codex.mkdir(parents=True)
        (codex / "config.toml").write_text('writable_roots = ["~/.agents/skills/agmsg/runtime"]\n')
        plugins = home / ".claude/plugins"
        plugins.mkdir(parents=True)
        (plugins / "installed_plugins.json").write_text('{"codex@openai-codex-mirror": true}\n')
        (plugins / "known_marketplaces.json").write_text('{"repo": "openai/codex-plugin-cc-docs"}\n')
        proc = run_check(base, "remnants", "--home", str(home))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(proc.stdout, "")

    def test_absolute_writable_root_is_a_remnant(self) -> None:
        base = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        home = base / "home"
        codex = home / ".codex"
        codex.mkdir(parents=True)
        (codex / "config.toml").write_text(
            'writable_roots = ["/Users/toku345/.agents/skills/agmsg/db", '
            '"/Users/toku345/.agents/skills/agmsg/runtime"]\n'
        )
        proc = run_check(base, "remnants", "--home", str(home))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(f"agmsg\tcontains\t{codex / 'config.toml'}\t/.agents/skills/agmsg/db", proc.stdout.splitlines())
        self.assertNotIn("/.agents/skills/agmsg/run", proc.stdout)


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
        self.assertEqual(proc.stdout, expect(".bashrc", oss=("linux",)))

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
        self.assertEqual(proc.stdout, expect(".bashrc", oss=("linux",)))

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
        self.assertEqual(proc.stdout, expect(".config/ghostty/config", oss=("darwin",)))

    @needs_chezmoi
    def test_encrypted_target_drops_age_suffix(self) -> None:
        path = self.repo / "encrypted_dot_plain.txt.age"
        path.write_text("age-ciphertext\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".plain.txt"))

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
        self.assertEqual(proc.stdout, expect(".codex-fugu/config.toml", fugu=(True,)))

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

    @needs_chezmoi
    def test_unmanaged_deletion_passes(self) -> None:
        path = self.repo / "docs/readme.md"
        path.parent.mkdir()
        path.write_text("notes\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete unmanaged")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_rename_to_a_different_target_is_missing(self) -> None:
        path = self.repo / "dot_bashrc"
        path.write_text("echo bash\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        (self.repo / "dot_zshrc").write_text("echo zsh\n")
        head = commit_all(self.repo, "rename to zsh")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".bashrc", oss=("linux",)))

    @needs_chezmoi
    def test_subdirectory_ignore_covers_the_deleted_target(self) -> None:
        path = self.repo / "private_dot_claude/notes.txt"
        path.parent.mkdir(parents=True)
        path.write_text("note\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        moved = self.repo / "private_dot_claude/commands/notes.txt"
        moved.parent.mkdir()
        moved.write_text("note\n")
        (self.repo / "private_dot_claude/.chezmoiignore").write_text("notes.txt\ncommands/\n")
        head = commit_all(self.repo, "move into subdirectory ignore")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, "")

    @needs_chezmoi
    def test_vpn_check_deletion_is_missing(self) -> None:
        ignore = self.repo / "private_dot_config/starship/.chezmoiignore.tmpl"
        ignore.parent.mkdir(parents=True)
        shutil.copy(ROOT / "private_dot_config/starship/.chezmoiignore.tmpl", ignore)
        path = self.repo / "private_dot_config/starship/encrypted_executable_check-vpn.sh.age"
        path.write_text("age-ciphertext\n")
        base = commit_all(self.repo, "base")
        path.unlink()
        head = commit_all(self.repo, "delete vpn helper")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".config/starship/check-vpn.sh", oss=("darwin",), vpn=(True,)))

    @needs_chezmoi
    def test_directory_replaced_by_file_is_missing(self) -> None:
        nested = self.repo / "private_dot_foo/bar"
        nested.parent.mkdir()
        nested.write_text("bar\n")
        base = commit_all(self.repo, "base")
        shutil.rmtree(nested.parent)
        (self.repo / "private_dot_foo").write_text("file\n")
        head = commit_all(self.repo, "replace directory with file")
        proc = self._gate(base, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".foo/bar"))
        alone = self.repo / "dot_alone"
        alone.write_text("a\n")
        file_base = commit_all(self.repo, "file")
        alone.unlink()
        child = self.repo / "dot_alone/child"
        child.parent.mkdir()
        child.write_text("c\n")
        file_head = commit_all(self.repo, "replace file with directory")
        proc = self._gate(file_base, file_head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".alone"))

    @needs_chezmoi
    def test_force_push_uses_merge_base(self) -> None:
        bashrc = self.repo / "dot_bashrc"
        bashrc.write_text("echo bash\n")
        commit_all(self.repo, "root")
        git(self.repo, "checkout", "-b", "abandoned")
        (self.repo / "dot_zshrc").write_text("echo zsh\n")
        before = commit_all(self.repo, "abandoned tip")
        git(self.repo, "checkout", "main")
        bashrc.unlink()
        head = commit_all(self.repo, "rewritten tip")
        ancestor = subprocess.run(["git", "-C", str(self.repo), "merge-base", "--is-ancestor", before, head], check=False)
        self.assertEqual(ancestor.returncode, 1)
        proc = self._gate(before, head)
        self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout, expect(".bashrc", oss=("linux",)))
        self.assertNotIn(".zshrc", proc.stdout)

    def test_ignore_data_keys_are_enabled(self) -> None:
        keys: set[str] = set()
        for path in ROOT.rglob(".chezmoiignore*"):
            if not path.is_file() or ".git" in path.parts:
                continue
            keys.update(re.findall(r'index \. "([^"]+)"', path.read_text(encoding="utf-8")))
        source = CHECK.read_text(encoding="utf-8")
        self.assertEqual(keys, {"codexFugu", "vpn_check"})
        for key in keys:
            self.assertIn(f"{key} = {{'true' if", source)
