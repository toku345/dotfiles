#!/usr/bin/env python3
import argparse
import json
import os
import sys
import tomllib
from pathlib import Path

_EDGE = frozenset("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")

def _load() -> dict:
    with Path(__file__).with_name("remnants.toml").open("rb") as handle:
        return tomllib.load(handle)

def under(home: Path, value: str) -> Path:
    return home / value[2:] if value.startswith("~/") else home if value == "~" else Path(value)

def _bounded(line: str, text: str) -> bool:
    start = 0
    size = len(text)
    while True:
        index = line.find(text, start)
        if index < 0:
            return False
        before = line[index - 1] if index else ""
        after = line[index + size] if index + size < len(line) else ""
        if (text.startswith("/") or before not in _EDGE) and after not in _EDGE:
            return True
        start = index + 1

def line_has(path: Path, text: str) -> bool:
    if not path.is_file():
        return False
    return any(_bounded(line, text) for line in path.read_text(encoding="utf-8", errors="replace").splitlines())

def project_hits(home: Path, hooks: list[dict]) -> list[str]:
    found: list[str] = []
    reported: set[Path] = set()
    for row in hooks:
        root = under(home, row["teams"])
        if not root.is_dir():
            continue
        for config in sorted(root.glob("*/config.json")):
            try:
                agents = json.loads(config.read_text(encoding="utf-8", errors="replace")).get("agents")
            except (OSError, json.JSONDecodeError, AttributeError) as err:
                if config not in reported:
                    sys.stderr.write(f"{config}: {err}\n")
                    reported.add(config)
                continue
            if not isinstance(agents, dict):
                continue
            for agent in agents.values():
                regs = agent.get("registrations") if isinstance(agent, dict) else []
                for reg in (regs if isinstance(regs, list) else []):
                    project = reg.get("project") if isinstance(reg, dict) else None
                    path = Path(project) if isinstance(project, str) else None
                    if path is None or not path.is_absolute() or ".." in path.parts or reg.get("type") != row["type"]:
                        continue
                    target = path / row["file"]
                    if line_has(target, row["text"]):
                        found.append(f"{row['tool']}\tcontains\t{target}\t{row['text']}")
    return found

def remnants(home: Path) -> list[str]:
    data = _load()
    found = [
        f"{row['tool']}\texists\t{under(home, row['path'])}"
        for row in data["exists"]
        if os.path.lexists(under(home, row["path"]))
    ]
    found += [
        f"{row['tool']}\tcontains\t{under(home, row['path'])}\t{row['text']}"
        for row in data["contains"]
        if line_has(under(home, row["path"]), row["text"])
    ]
    return sorted(found + project_hits(home, data["hooks"]))

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="chezmoi が置いていない残骸を報告する。ファイルは消さない。")
    parser.add_argument("--home")
    args = parser.parse_args(argv)
    home = Path.home() if args.home is None else Path(args.home).expanduser()
    lines = remnants(home if home.is_absolute() else Path.cwd() / home)
    sys.stdout.write("".join(line + "\n" for line in lines))
    return 1 if lines else 0

if __name__ == "__main__":
    sys.exit(main())
