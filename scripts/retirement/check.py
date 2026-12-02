#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

NO_PARENT = "0" * 40

# chezmoi が置いていない残骸。置いたファイルは .chezmoiremove が消す。
EXISTS = (
    ("agmsg", "~/.agents/skills/agmsg"), ("agmsg", "~/.claude/commands/agmsg.md"),
    ("agmsg", "~/.copilot/skills/agmsg"), ("agmsg", "~/.config/opencode/skills/agmsg"),
    ("agmsg", "~/.hermes/skills/agmsg"), ("agmsg", "~/.grok/skills/agmsg"),
    ("agmsg", "~/.agents/agmsg.ps1"), ("agmsg", "~/.agents/agmsg-run.sh"),
    ("agmsg", "~/.agents/run/sqlite3-shim.cache"),
    ("codex-plugin-cc", "~/.claude/plugins/data/codex-openai-codex"),
    ("codex-plugin-cc", "~/.claude/plugins/cache/openai-codex"),
    ("codex-plugin-cc", "~/.claude/plugins/marketplaces/openai-codex"),
)
CONTAINS = (
    ("agmsg", "~/.codex/config.toml", "/.agents/skills/agmsg/db"),
    ("agmsg", "~/.codex/config.toml", "/.agents/skills/agmsg/teams"),
    ("agmsg", "~/.codex/config.toml", "/.agents/skills/agmsg/run"),
    ("agmsg", "~/.agents/bin/sqlite3", "sqlite3 compatibility shim for agmsg"),
    ("codex-plugin-cc", "~/.claude/plugins/installed_plugins.json", "codex@openai-codex"),
    ("codex-plugin-cc", "~/.claude/plugins/known_marketplaces.json", "openai/codex-plugin-cc"),
)
PROJECTS = (
    ("agmsg", "~/.agents/skills/agmsg/teams", "claude-code", ".claude/settings.local.json", "skills/agmsg/scripts/check-inbox.sh"),
    ("agmsg", "~/.agents/skills/agmsg/teams", "codex", ".codex/hooks.json", "skills/agmsg/scripts/check-inbox.sh"),
    ("agmsg", "~/.agents/skills/agmsg/teams", "copilot", ".github/hooks/agmsg.json", "skills/agmsg/scripts/check-inbox.sh"),
)

def sh(args: list[str], data: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
    proc = subprocess.run(args, input=data, capture_output=True)
    if proc.returncode != 0:
        sys.stderr.write((proc.stderr.decode(errors="replace").strip() or "failed") + "\n")
        raise SystemExit(2)
    return proc

def chezmoi(source: Path, dest: Path, os_name: str, args: list[str]) -> subprocess.CompletedProcess[bytes]:
    binary = shutil.which("chezmoi")
    if binary is None:
        sys.stderr.write("chezmoi が PATH にありません\n")
        raise SystemExit(2)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "chezmoi.toml").write_text(f'[data.chezmoi]\nos = "{os_name}"\n', encoding="utf-8")
        proc = subprocess.run(
            [binary, "--config", str(root / "chezmoi.toml"), "--source", str(source),
             "--destination", str(dest), "--cache", str(root / "cache"),
             "--persistent-state", str(root / "state.boltdb"), "--refresh-externals=never",
             "--no-tty", *args],
            capture_output=True,
        )
    if proc.returncode != 0:
        sys.stderr.write((proc.stderr.decode(errors="replace").strip() or "chezmoi に失敗しました") + "\n")
        raise SystemExit(2)
    return proc

def under(home: Path, value: str) -> Path:
    return home / value[2:] if value.startswith("~/") else home if value == "~" else Path(value)

def line_has(path: Path, text: str) -> bool:
    return path.is_file() and any(text in line for line in path.read_text(encoding="utf-8", errors="replace").splitlines())

def project_hits(home: Path) -> list[str]:
    found: list[str] = []
    for tool, teams, agent_type, relative, text in PROJECTS:
        root = under(home, teams)
        if not root.is_dir():
            continue
        for config in sorted(root.glob("*/config.json")):
            try:
                agents = json.loads(config.read_text(encoding="utf-8", errors="replace")).get("agents")
            except (OSError, json.JSONDecodeError, AttributeError):
                continue
            if not isinstance(agents, dict):
                continue
            for agent in agents.values():
                regs = agent.get("registrations") if isinstance(agent, dict) else []
                for reg in (regs if isinstance(regs, list) else []):
                    project = reg.get("project") if isinstance(reg, dict) else None
                    path = Path(project) if isinstance(project, str) else None
                    if path is None or not path.is_absolute() or ".." in path.parts or reg.get("type") != agent_type:
                        continue
                    target = path / relative
                    if line_has(target, text):
                        found.append(f"{tool}\tcontains\t{target}\t{text}")
    return found

def remnants(home: Path) -> list[str]:
    found = [f"{tool}\texists\t{under(home, path)}" for tool, path in EXISTS if os.path.lexists(under(home, path))]
    found += [f"{tool}\tcontains\t{under(home, path)}\t{text}" for tool, path, text in CONTAINS if line_has(under(home, path), text)]
    return sorted(found + project_hits(home))

def gate(root: Path, base: str, head: str) -> list[str]:
    if base == NO_PARENT:
        return []
    point = sh(["git", "-C", str(root), "merge-base", base, head]).stdout.decode().strip()
    diff = sh(["git", "-C", str(root), "diff", "--no-renames", "--diff-filter=D", "-z", "--name-only", point, head])
    deleted = [part.decode() for part in diff.stdout.split(b"\0") if part]
    if not deleted:
        return []
    with tempfile.TemporaryDirectory() as raw:
        tmp, old, dest, remove = Path(raw), Path(raw) / "old", Path(raw) / "dest", Path(raw) / "remove"
        old.mkdir()
        sh(["tar", "-x", "-C", str(old)], sh(["git", "-C", str(root), "archive", point]).stdout)
        managed: set[str] = set()
        for os_name in ("linux", "darwin"):
            out = chezmoi(old, tmp / "managed", os_name, ["managed", "--include=files,symlinks", "--path-style=source-relative"])
            managed.update(line.decode() for line in out.stdout.splitlines() if line)
        sources = [path for path in deleted if path in managed]
        if not sources:
            return []
        targets: list[str] = []
        for source in sources:
            relative = Path(chezmoi(old, dest, "linux", ["--source-path", "target-path", str(old / source)]).stdout.decode().strip()).relative_to(dest).as_posix()
            targets.append(relative)
            (dest / relative).parent.mkdir(parents=True, exist_ok=True)
            (dest / relative).write_text("x\n", encoding="utf-8")
        remove.mkdir()
        shown = subprocess.run(["git", "-C", str(root), "show", f"{head}:.chezmoiremove"], capture_output=True)
        (remove / ".chezmoiremove").write_bytes(shown.stdout if shown.returncode == 0 else b"")
        covered = {line[3:] for os_name in ("linux", "darwin") for line in chezmoi(remove, dest, os_name, ["status", "--path-style=relative"]).stdout.decode().splitlines() if len(line) >= 4 and line[1] == "D" and line[2] == " "}
    return sorted(set(targets) - covered)

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="残骸の報告と、.chezmoiremove の抜けの検査。ファイルは消さない。")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("remnants").add_argument("--home")
    gate_cmd = sub.add_parser("gate")
    gate_cmd.add_argument("base")
    gate_cmd.add_argument("head")
    args = parser.parse_args(argv)
    if args.command == "remnants":
        home = Path.home() if args.home is None else Path(args.home).expanduser()
        lines = remnants(home if home.is_absolute() else Path.cwd() / home)
    else:
        top = Path(sh(["git", "-C", str(Path.cwd()), "rev-parse", "--show-toplevel"]).stdout.decode().strip())
        lines = [f"missing\t{path}" for path in gate(top, args.base, args.head)]
    sys.stdout.write("".join(line + "\n" for line in lines))
    return 1 if lines else 0

if __name__ == "__main__":
    sys.exit(main())
