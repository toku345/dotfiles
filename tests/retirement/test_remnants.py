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
REMNANTS = ROOT / "scripts/retirement/remnants.py"


def run_remnants(repo: Path, home: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(REMNANTS), "--home", home],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )


class RemnantTests(unittest.TestCase):
    def test_clean_home_is_quiet(self) -> None:
        home = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        proc = run_remnants(home, str(home))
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
        proc = run_remnants(base, str(home))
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
        proc = run_remnants(base, str(home))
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
        proc = run_remnants(base, str(home))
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
        proc = run_remnants(base, str(home))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(f"agmsg\tcontains\t{codex / 'config.toml'}\t/.agents/skills/agmsg/db", proc.stdout.splitlines())
        self.assertNotIn("/.agents/skills/agmsg/run", proc.stdout)
