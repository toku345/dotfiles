#!/usr/bin/env python3

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import tomllib
from dataclasses import dataclass
from pathlib import Path

MAX_TEXT_BYTES = 8 * 1024 * 1024
_NO_PARENT = "0" * 40
_EDGE = frozenset("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.")


class ListError(Exception):
    pass


@dataclass(frozen=True)
class Check:
    kind: str
    path: str
    text: str
    teams: str
    agent_type: str
    relative: str


@dataclass(frozen=True)
class Tool:
    id: str
    removed: tuple[str, ...]
    checks: tuple[Check, ...]


def expand_home(value: str, home: Path) -> str:
    if value == "~":
        return str(home)
    if value.startswith("~/"):
        return str(home / value[2:])
    return value


def load_tools(path: Path) -> list[Tool]:
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except OSError as err:
        raise ListError(f"引退リストを読めません: {path}: {err}") from err
    except tomllib.TOMLDecodeError as err:
        raise ListError(f"引退リストの形式が違います: {path}: {err}") from err

    rows = data.get("tool")
    if not isinstance(rows, list) or not rows:
        raise ListError("引退リストに [[tool]] がありません")

    tools: list[Tool] = []
    seen: set[str] = set()
    for row in rows:
        tools.append(_tool(row, seen))
    return tools


def _tool(row: object, seen: set[str]) -> Tool:
    if not isinstance(row, dict):
        raise ListError("[[tool]] はテーブルである必要があります")
    tool_id = row.get("id")
    if not isinstance(tool_id, str) or not tool_id.strip() or _breaks_line(tool_id):
        raise ListError("tool.id が空です")
    if tool_id in seen:
        raise ListError(f"tool.id が重複しています: {tool_id}")
    seen.add(tool_id)

    issue = row.get("issue")
    if not isinstance(issue, int):
        raise ListError(f"{tool_id}: issue は整数である必要があります")

    removed = row.get("removed")
    if not isinstance(removed, list):
        raise ListError(f"{tool_id}: removed は配列である必要があります")
    paths: list[str] = []
    for item in removed:
        if not isinstance(item, str) or not item or item.startswith(("/", "./")) or "\\" in item:
            raise ListError(f"{tool_id}: removed のパスが source 相対ではありません: {item!r}")
        if item.endswith("/"):
            raise ListError(f"{tool_id}: removed はファイルパスです: {item}")
        paths.append(item)

    raw_checks = row.get("checks", [])
    if not isinstance(raw_checks, list):
        raise ListError(f"{tool_id}: checks は配列である必要があります")
    checks = tuple(_check(tool_id, item) for item in raw_checks)
    return Tool(tool_id, tuple(paths), checks)


def _check(tool_id: str, row: object) -> Check:
    if not isinstance(row, dict):
        raise ListError(f"{tool_id}: check はテーブルである必要があります")
    kind = row.get("kind")
    if kind not in {"exists", "contains", "registered_project_contains"}:
        raise ListError(f"{tool_id}: 未知の kind です: {kind!r}")
    if kind == "registered_project_contains":
        teams = _required_text(row, "teams", tool_id)
        agent_type = _required_text(row, "agent_type", tool_id)
        relative = _required_text(row, "relative", tool_id)
        text = _required_text(row, "text", tool_id)
        rel = Path(relative)
        if rel.is_absolute() or ".." in rel.parts or "\\" in relative:
            raise ListError(f"{tool_id}: relative は project の中の相対パスです: {relative}")
        return Check(kind, "", text, teams, agent_type, relative)

    path = _required_text(row, "path", tool_id)
    text = ""
    if kind == "contains":
        text = _required_text(row, "text", tool_id)
    return Check(kind, path, text, "", "", "")


def _required_text(row: dict, key: str, tool_id: str) -> str:
    value = row.get(key)
    if not isinstance(value, str) or not value or _breaks_line(value):
        raise ListError(f"{tool_id}: {key} がありません")
    return value


def _breaks_line(value: str) -> bool:
    return any(char in value for char in "\t\r\n")


def collect_remnants(tools: list[Tool], home: Path) -> list[str]:
    found: set[str] = set()
    for tool in tools:
        for check in tool.checks:
            found.update(_run_check(tool.id, check, home))
    return sorted(found)


def _run_check(tool_id: str, check: Check, home: Path) -> list[str]:
    if check.kind == "exists":
        path = Path(expand_home(check.path, home))
        if os.path.lexists(path):
            return [f"{tool_id}\texists\t{path}"]
        return []
    if check.kind == "contains":
        path = Path(expand_home(check.path, home))
        return _contains_lines(tool_id, path, check.text, home, "contains")
    return _project_lines(tool_id, check, home)


def _contains_lines(tool_id: str, path: Path, text: str, home: Path, kind: str) -> list[str]:
    if not path.is_file():
        return []
    body = _read_text(path)
    for needle in _needles(text, home):
        if _has_needle(body, needle):
            return [f"{tool_id}\t{kind}\t{path}\t{needle}"]
    return []


def _has_needle(body: str, needle: str) -> bool:
    start = 0
    size = len(needle)
    while True:
        index = body.find(needle, start)
        if index < 0:
            return False
        before = body[index - 1] if index else ""
        after = body[index + size] if index + size < len(body) else ""
        if before not in _EDGE and after not in _EDGE:
            return True
        start = index + 1


def _needles(text: str, home: Path) -> list[str]:
    expanded = expand_home(text, home)
    if expanded == text:
        return [expanded]
    return [expanded, text]


def _read_text(path: Path) -> str:
    try:
        size = path.stat().st_size
    except OSError as err:
        raise ListError(f"読めません: {path}: {err}") from err
    if size > MAX_TEXT_BYTES:
        raise ListError(f"ファイルが大きすぎます: {path}")
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError as err:
        raise ListError(f"読めません: {path}: {err}") from err


def _project_lines(tool_id: str, check: Check, home: Path) -> list[str]:
    teams = Path(expand_home(check.teams, home))
    if not teams.is_dir():
        return []
    children = sorted((path for path in teams.iterdir() if path.is_dir()), key=lambda path: path.name)
    if not children:
        return [f"{tool_id}\tmissing_config\t{teams}"]
    lines: list[str] = []
    for child in children:
        config = child / "config.json"
        if not config.is_file():
            lines.append(f"{tool_id}\tmissing_config\t{child}")
            continue
        try:
            projects = _projects(config, check.agent_type)
        except json.JSONDecodeError:
            lines.append(f"{tool_id}\tmissing_config\t{config}")
            continue
        for root in projects:
            lines.extend(
                _contains_lines(
                    tool_id,
                    root / check.relative,
                    check.text,
                    home,
                    "registered_project_contains",
                )
            )
    return lines


def _projects(config: Path, agent_type: str) -> list[Path]:
    data = json.loads(_read_text(config))
    agents = data.get("agents") if isinstance(data, dict) else None
    if not isinstance(agents, dict):
        return []
    found: list[Path] = []
    for agent in agents.values():
        if not isinstance(agent, dict):
            continue
        registrations = agent.get("registrations")
        if not isinstance(registrations, list):
            continue
        for registration in registrations:
            project = _project_path(registration, agent_type)
            if project is not None:
                found.append(project)
    return found


def _project_path(registration: object, agent_type: str) -> Path | None:
    if not isinstance(registration, dict) or registration.get("type") != agent_type:
        return None
    project = registration.get("project")
    if not isinstance(project, str) or not project or _breaks_line(project):
        return None
    path = Path(project)
    if not path.is_absolute() or ".." in path.parts:
        return None
    return path


def chezmoi_managed(source: Path) -> set[str]:
    binary = shutil.which("chezmoi")
    if binary is None:
        raise ListError("chezmoi が PATH にありません")
    found: set[str] = set()
    for os_name in ("linux", "darwin"):
        found.update(_managed_for_os(binary, source, os_name))
    return found


def _managed_for_os(binary: str, source: Path, os_name: str) -> set[str]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        config = root / "chezmoi.toml"
        config.write_text(f'[data.chezmoi]\nos = "{os_name}"\n', encoding="utf-8")
        proc = subprocess.run(
            [
                binary,
                "--config",
                str(config),
                "--source",
                str(source),
                "--destination",
                str(root / "dest"),
                "--cache",
                str(root / "cache"),
                "--persistent-state",
                str(root / "state.boltdb"),
                "--refresh-externals=never",
                "--no-tty",
                "managed",
                "--include=files,scripts,symlinks",
                "--path-style=source-relative",
            ],
            check=False,
            capture_output=True,
        )
    if proc.returncode != 0:
        detail = proc.stderr.decode(errors="replace").strip()
        raise ListError(detail or f"chezmoi managed に失敗しました ({os_name})")
    return {line.decode() for line in proc.stdout.splitlines() if line}


def deleted_managed_paths(root: Path, base: str, head: str) -> list[str]:
    if base == _NO_PARENT:
        return []
    point = _merge_base(root, base, head)
    deleted = _git_deleted(root, point, head)
    if not deleted:
        return []
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "src"
        source.mkdir()
        archive = subprocess.run(
            ["git", "-C", str(root), "archive", point],
            check=False,
            capture_output=True,
        )
        if archive.returncode != 0:
            detail = archive.stderr.decode(errors="replace").strip()
            raise ListError(_missing_base(detail))
        extracted = subprocess.run(
            ["tar", "-x", "-C", str(source)],
            input=archive.stdout,
            check=False,
            capture_output=True,
        )
        if extracted.returncode != 0:
            detail = extracted.stderr.decode(errors="replace").strip()
            raise ListError(detail or "source の展開に失敗しました")
        managed = chezmoi_managed(source)
    return sorted(path for path in deleted if path in managed)


def _merge_base(root: Path, base: str, head: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(root), "merge-base", base, head],
        check=False,
        capture_output=True,
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode(errors="replace").strip()
        raise ListError(_missing_base(detail))
    return proc.stdout.decode().strip()


def _git_deleted(root: Path, base: str, head: str) -> list[str]:
    proc = subprocess.run(
        [
            "git",
            "-C",
            str(root),
            "diff",
            "--no-renames",
            "--diff-filter=D",
            "-z",
            "--name-only",
            base,
            head,
        ],
        check=False,
        capture_output=True,
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode(errors="replace").strip()
        raise ListError(_missing_base(detail))
    return [part.decode() for part in proc.stdout.split(b"\0") if part]


def _missing_base(detail: str) -> str:
    reason = "削除差分を取れません。base がこの clone に無いと merge-base は失敗します"
    return f"{reason}: {detail}" if detail else reason


def missing_entries(deleted: list[str], tools: list[Tool]) -> list[str]:
    listed = {path for tool in tools for path in tool.removed}
    return [path for path in deleted if path not in listed]


def repo_root(start: Path) -> Path:
    proc = subprocess.run(
        ["git", "-C", str(start), "rev-parse", "--show-toplevel"],
        check=False,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise ListError(proc.stderr.strip() or "git リポジトリではありません")
    return Path(proc.stdout.strip())


def _home(value: str | None) -> Path:
    if value is None:
        return Path.home()
    home = Path(value).expanduser()
    if not home.is_absolute():
        home = Path.cwd() / home
    return home


def _add_list_arg(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--list",
        type=Path,
        default=Path(__file__).resolve().parent / "retired.toml",
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "引退リストを読む。remnants は手元の残骸を報告するだけで、ファイルは消さない。"
            "removed は、消した chezmoi 管理パスがリストに無いと失敗する。"
        )
    )
    sub = parser.add_subparsers(dest="command", required=True)

    remnants = sub.add_parser("remnants", help="手元の残骸を報告する")
    remnants.add_argument("--home", help="調べるホーム。省略時は $HOME")
    _add_list_arg(remnants)

    removed = sub.add_parser("removed", help="消した管理パスがリストにあるか調べる")
    removed.add_argument("base")
    removed.add_argument("head")
    _add_list_arg(removed)

    args = parser.parse_args(argv)
    try:
        tools = load_tools(args.list)
        if args.command == "remnants":
            lines = collect_remnants(tools, _home(args.home))
            code = 1 if lines else 0
        else:
            root = repo_root(Path.cwd())
            deleted = deleted_managed_paths(root, args.base, args.head)
            lines = [f"missing\t{path}" for path in missing_entries(deleted, tools)]
            code = 1 if lines else 0
    except ListError as err:
        print(err, file=sys.stderr)
        return 2
    for line in lines:
        print(line)
    return code


if __name__ == "__main__":
    sys.exit(main())
