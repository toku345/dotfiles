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
_EDGE = frozenset("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")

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

def _toml(os_name: str, fugu: bool, vpn: bool) -> str:
    return (
        'encryption = "age"\n[data]\n'
        f"codexFugu = {'true' if fugu else 'false'}\n"
        f"vpn_check = {'true' if vpn else 'false'}\n"
        "[data.chezmoi]\n"
        f'os = "{os_name}"\n'
    )

def chezmoi(source: Path, dest: Path, os_name: str, fugu: bool, vpn: bool, args: list[str], allow: str = "") -> subprocess.CompletedProcess[bytes]:
    binary = shutil.which("chezmoi")
    if binary is None:
        sys.stderr.write("chezmoi が PATH にありません\n")
        raise SystemExit(2)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "chezmoi.toml").write_text(_toml(os_name, fugu, vpn), encoding="utf-8")
        proc = subprocess.run(
            [binary, "--config", str(root / "chezmoi.toml"), "--source", str(source),
             "--destination", str(dest), "--cache", str(root / "cache"),
             "--persistent-state", str(root / "state.boltdb"), "--refresh-externals=never",
             "--no-tty", *args],
            capture_output=True,
        )
    err = proc.stderr.decode(errors="replace")
    if proc.returncode != 0 and (not allow or allow not in err):
        sys.stderr.write((err.strip() or "chezmoi に失敗しました") + "\n")
        raise SystemExit(2)
    return proc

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

def project_hits(home: Path) -> list[str]:
    found: list[str] = []
    reported: set[Path] = set()
    for tool, teams, agent_type, relative, text in PROJECTS:
        root = under(home, teams)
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

def _managed(source: Path, dest: Path, os_name: str, fugu: bool, vpn: bool, style: str) -> set[str] | None:
    proc = chezmoi(source, dest, os_name, fugu, vpn, ["managed", "--include=files,symlinks", f"--path-style={style}"], allow="inconsistent state")
    if proc.returncode != 0:
        return None
    return {line.decode() for line in proc.stdout.splitlines() if line}

def _removed(source: Path, dest: Path, os_name: str, fugu: bool, vpn: bool, rel: str) -> bool:
    planted = dest / rel
    planted.parent.mkdir(parents=True, exist_ok=True)
    planted.write_text("x\n", encoding="utf-8")
    proc = chezmoi(source, dest, os_name, fugu, vpn, ["status", "--recursive=false", "--path-style=relative", str(planted)], allow="not managed")
    return any(len(line) >= 4 and line[1] == "D" and line[2] == " " and line[3:] == rel for line in proc.stdout.decode().splitlines())

def _place(old: Path, judge: Path, source: str) -> None:
    src, dst, parent = old / source, judge / source, judge
    for part in Path(source).parts[:-1]:
        parent = parent / part
        if parent.is_symlink() or (parent.exists() and not parent.is_dir()):
            parent.unlink()
        if not parent.exists():
            parent.mkdir()
    if dst.is_dir() and not dst.is_symlink():
        shutil.rmtree(dst)
    elif dst.is_symlink() or dst.exists():
        dst.unlink()
    if src.is_dir() and not src.is_symlink():
        shutil.copytree(src, dst)
    else:
        shutil.copy2(src, dst)

def _commit(root: Path, rev: str) -> bool:
    return subprocess.run(["git", "-C", str(root), "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}"], capture_output=True).returncode == 0

def _origin_default(root: Path) -> str | None:
    proc = subprocess.run(["git", "-C", str(root), "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], capture_output=True)
    if proc.returncode == 0 and _commit(root, proc.stdout.decode().strip()):
        return proc.stdout.decode().strip()
    for name in ("origin/main", "origin/master"):
        if _commit(root, name):
            return name
    return None

def _point(root: Path, base: str, head: str) -> str:
    for rev in (base, head):
        if not _commit(root, rev):
            sys.stderr.write(f"{rev} を解決できません\n")
            raise SystemExit(2)
    for left in (base, _origin_default(root)):
        if left is None:
            continue
        proc = subprocess.run(["git", "-C", str(root), "merge-base", left, head], capture_output=True)
        if proc.returncode == 0:
            return proc.stdout.decode().strip()
    sys.stderr.write("比較元を解決できません\n")
    raise SystemExit(2)

def _scan(old: Path, new: Path, dest: Path, tmp: Path, os_name: str, fugu: bool, vpn: bool, deleted: list[str]) -> list[str]:
    label = f"codexFugu={'true' if fugu else 'false'},vpn_check={'true' if vpn else 'false'}"
    old_managed = _managed(old, dest, os_name, fugu, vpn, "source-relative")
    head_targets = _managed(new, dest, os_name, fugu, vpn, "relative")
    if old_managed is None or head_targets is None:
        sys.stderr.write("chezmoi managed が inconsistent state を返しました\n")
        raise SystemExit(2)
    sources = [source for source in deleted if source in old_managed]
    if not sources:
        return []
    proc = chezmoi(old, dest, os_name, fugu, vpn, ["--source-path", "target-path", *[str(old / source) for source in sources]])
    targets = [Path(line.decode().strip()).relative_to(dest).as_posix() for line in proc.stdout.splitlines() if line.strip()]
    pending = [(source, rel) for source, rel in zip(sources, targets, strict=True) if rel not in head_targets]
    if not pending:
        return []
    judge = tmp / f"judge-{os_name}-{int(fugu)}-{int(vpn)}"
    shutil.copytree(new, judge)
    for source, _rel in pending:
        try:
            _place(old, judge, source)
        except OSError as err:
            sys.stderr.write(f"{source}: {err}\n")
            raise SystemExit(2)
    restored = _managed(judge, dest, os_name, fugu, vpn, "relative")
    found: list[str] = []
    for _source, rel in pending:
        if restored is not None and rel not in restored:
            continue
        if not _removed(new, dest, os_name, fugu, vpn, rel):
            found.append(f"{os_name}\t{label}\t{rel}")
    return found

def gate(root: Path, base: str, head: str) -> list[str]:
    if base == NO_PARENT:
        return []
    point = _point(root, base, head)
    diff = sh(["git", "-C", str(root), "diff", "--no-renames", "--diff-filter=D", "-z", "--name-only", point, head])
    deleted = [part.decode() for part in diff.stdout.split(b"\0") if part]
    if not deleted:
        return []
    with tempfile.TemporaryDirectory() as raw:
        tmp = Path(raw)
        old, new, dest = tmp / "old", tmp / "new", tmp / "dest"
        for tree, rev in ((old, point), (new, head)):
            tree.mkdir()
            sh(["tar", "-x", "-C", str(tree)], sh(["git", "-C", str(root), "archive", rev]).stdout)
        dest.mkdir()
        missing: list[str] = []
        for os_name in ("linux", "darwin"):
            for fugu in (False, True):
                for vpn in (False, True):
                    missing.extend(_scan(old, new, dest, tmp, os_name, fugu, vpn, deleted))
    return sorted(set(missing))

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="残骸の報告と、.chezmoiremove の抜けの検査。ファイルは消さない。")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("remnants").add_argument("--home")
    note = "指定 ref のテンプレートを評価する。レビュー済みの ref か CI で使う。"
    gate_cmd = sub.add_parser("gate", help=note, description=note)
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
