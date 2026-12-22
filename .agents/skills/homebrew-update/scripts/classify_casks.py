#!/usr/bin/env python3
"""Classify installed Homebrew Casks from three public brew commands."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
from typing import Any


SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
USER_TIMED_CASKS = {"codex", "claude-code"}
FLIGHT_KEYS = {
    "preflight",
    "postflight",
    "preflight_steps",
    "postflight_steps",
    "uninstall_preflight",
    "uninstall_postflight",
    "uninstall_preflight_steps",
    "uninstall_postflight_steps",
}
UNCLEAR_CONTAINER_TYPES = {"p7zip", "seven_zip", "generic_unar", "rar", "sit", "cab", "xar"}
UNCLEAR_URL_SUFFIXES = (".7z", ".rar", ".sit", ".cab", ".xar")
OFFICIAL_TAP = "homebrew/cask"

LIST_ARGS = ("list", "--cask", "-1")
INFO_ARGS = ("info", "--cask", "--installed", "--json=v2")
OUTDATED_ARGS = ("outdated", "--cask", "--json=v2")


class FetchError(Exception):
    """A brew command or its JSON cannot be used for classification."""


def brew_env() -> dict[str, str]:
    env = os.environ.copy()
    env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_ANALYTICS"] = "1"
    env["HOMEBREW_NO_ENV_HINTS"] = "1"
    return env


def run_brew(brew: str, args: tuple[str, ...]) -> str:
    command = " ".join((brew, *args))
    try:
        completed = subprocess.run(
            [brew, *args],
            check=False,
            capture_output=True,
            text=True,
            env=brew_env(),
        )
    except OSError as exc:
        raise FetchError(f"{command}: 実行できない ({exc})") from exc

    stderr = completed.stderr.strip()
    if completed.returncode != 0:
        detail = stderr or completed.stdout.strip() or f"exit {completed.returncode}"
        raise FetchError(f"{command}: 失敗した ({detail})")
    if stderr:
        raise FetchError(f"{command}: 標準エラーがある ({stderr})")
    return completed.stdout


def parse_list(stdout: str) -> list[str]:
    names: list[str] = []
    seen: set[str] = set()
    for raw in stdout.splitlines():
        name = raw.strip()
        if not name:
            continue
        if name in seen:
            raise FetchError(f"brew list --cask -1: 名前が重複している ({name})")
        seen.add(name)
        names.append(name)
    return names


def parse_json_object(stdout: str, command: str) -> dict[str, Any]:
    text = stdout.strip()
    if not text:
        raise FetchError(f"{command}: JSON が空")
    try:
        payload = json.loads(text)
    except json.JSONDecodeError as exc:
        raise FetchError(f"{command}: JSON として読めない ({exc})") from exc
    if not isinstance(payload, dict):
        raise FetchError(f"{command}: JSON の全体が object ではない")
    formulae = payload.get("formulae")
    casks = payload.get("casks")
    if not isinstance(formulae, list) or not isinstance(casks, list):
        raise FetchError(f"{command}: formulae と casks の配列がない")
    return payload


def cask_name(entry: dict[str, Any], command: str) -> str:
    for key in ("token", "name", "full_token"):
        value = entry.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    raise FetchError(f"{command}: 名前のない Cask がある")


def index_casks(payload: dict[str, Any], command: str) -> dict[str, dict[str, Any]]:
    indexed: dict[str, dict[str, Any]] = {}
    for entry in payload["casks"]:
        if not isinstance(entry, dict):
            raise FetchError(f"{command}: Cask 要素が object ではない")
        name = cask_name(entry, command)
        if name in indexed:
            raise FetchError(f"{command}: 名前が重複している ({name})")
        indexed[name] = entry
    return indexed


def text_or_dash(value: Any) -> str:
    if isinstance(value, str) and value.strip():
        return value.strip()
    if isinstance(value, list) and value:
        parts = [str(item).strip() for item in value if str(item).strip()]
        if parts:
            return ",".join(parts)
    return "-"


def installed_version(info: dict[str, Any] | None, outdated: dict[str, Any] | None) -> str:
    if info is not None:
        version = text_or_dash(info.get("installed"))
        if version != "-":
            return version
    if outdated is not None:
        return text_or_dash(outdated.get("installed_versions"))
    return "-"


def candidate_version(info: dict[str, Any] | None, outdated: dict[str, Any] | None) -> str:
    if outdated is not None:
        version = text_or_dash(outdated.get("current_version"))
        if version != "-":
            return version
    if info is not None:
        return text_or_dash(info.get("version"))
    return "-"


def replacement_text(info: dict[str, Any]) -> str:
    replacements: list[str] = []
    for key in (
        "deprecation_replacement_cask",
        "deprecation_replacement_formula",
        "disable_replacement_cask",
        "disable_replacement_formula",
    ):
        value = info.get(key)
        if isinstance(value, str) and value.strip():
            replacements.append(value.strip())
    if replacements:
        return "後継: " + ", ".join(replacements)
    return "後継は記録されていない"


def artifact_dicts(artifacts: Any) -> list[dict[str, Any]] | None:
    if not isinstance(artifacts, list):
        return None
    parsed: list[dict[str, Any]] = []
    for item in artifacts:
        if not isinstance(item, dict):
            return None
        parsed.append(item)
    return parsed


def nested_has_key(value: Any, keys: set[str]) -> bool:
    if isinstance(value, dict):
        if keys.intersection(value):
            return True
        return any(nested_has_key(item, keys) for item in value.values())
    if isinstance(value, list):
        return any(nested_has_key(item, keys) for item in value)
    return False


def container_type(container: Any) -> str | None:
    if isinstance(container, dict):
        value = container.get("type")
        if isinstance(value, str) and value.strip():
            return value.strip().lstrip(":").lower()
    if isinstance(container, str) and container.strip():
        return container.strip().lstrip(":").lower()
    return None


def review_reasons(info: dict[str, Any]) -> list[str]:
    reasons: list[str] = []
    tap = info.get("tap")
    if tap != OFFICIAL_TAP:
        reasons.append(f"サードパーティ tap ({tap})")

    version = info.get("version")
    if not isinstance(version, str) or not version.strip() or version.strip() == "latest":
        reasons.append("固定バージョンがない")

    sha256 = info.get("sha256")
    if not isinstance(sha256, str) or not SHA256_RE.fullmatch(sha256.strip()):
        reasons.append("SHA-256 がない")

    artifacts = artifact_dicts(info.get("artifacts"))
    if artifacts is None:
        reasons.append("artifacts を読めない")
    else:
        keys = {key for item in artifacts for key in item}
        if "pkg" in keys:
            reasons.append("pkg")
        if "installer" in keys:
            reasons.append("installer")
        if keys.intersection(FLIGHT_KEYS):
            reasons.append("インストール前後の処理")
        if nested_has_key(artifacts, {"launchctl"}):
            reasons.append("launchctl またはサービスの操作")
        if nested_has_key(artifacts, {"script"}):
            reasons.append("アンインストール時の script")

    depends_on = info.get("depends_on")
    if depends_on is None:
        depends_on = {}
    if not isinstance(depends_on, dict):
        reasons.append("依存を読めない")
    else:
        if depends_on.get("formula"):
            reasons.append("Formula 依存がある")
        if depends_on.get("cask"):
            reasons.append("Cask 依存がある")

    url = info.get("url")
    url_path = ""
    if isinstance(url, str) and url.strip():
        url_path = urllib.parse.urlsplit(url.strip()).path.lower()
    kind = container_type(info.get("container"))
    if kind in UNCLEAR_CONTAINER_TYPES or url_path.endswith(UNCLEAR_URL_SUFFIXES):
        reasons.append("展開用の依存が不明")

    return reasons


def mismatch_reasons(
    name: str,
    listed: set[str],
    info: dict[str, Any] | None,
    outdated: dict[str, Any] | None,
) -> list[str]:
    reasons: list[str] = []
    if name not in listed:
        reasons.append("brew list にない")
    if info is None:
        reasons.append("brew info にない")
    else:
        tap = info.get("tap")
        if not isinstance(tap, str) or not tap.strip():
            reasons.append("tap が空")
        artifacts = info.get("artifacts")
        if artifacts is not None and artifact_dicts(artifacts) is None:
            reasons.append("artifacts の形式が不正")
        auto_updates = info.get("auto_updates")
        if auto_updates not in (True, False, None):
            reasons.append("auto_updates の形式が不正")
        installed = info.get("installed")
        if installed in (None, ""):
            reasons.append("導入版が JSON にない")

    if outdated is not None:
        outdated_installed_raw = outdated.get("installed_versions")
        outdated_candidate_raw = outdated.get("current_version")
        outdated_installed = text_or_dash(outdated_installed_raw)
        outdated_candidate = text_or_dash(outdated_candidate_raw)
        if not isinstance(outdated_installed_raw, list) or outdated_installed == "-":
            reasons.append("outdated の導入版がない")
        if not isinstance(outdated_candidate_raw, str) or outdated_candidate == "-":
            reasons.append("outdated の候補版がない")
        if info is not None:
            info_installed = text_or_dash(info.get("installed"))
            if (
                info_installed != "-"
                and outdated_installed != "-"
                and info_installed != outdated_installed
            ):
                reasons.append(
                    f"導入版が一致しない (info={info_installed}, outdated={outdated_installed})"
                )
            info_candidate = text_or_dash(info.get("version"))
            if (
                info_candidate != "-"
                and outdated_candidate != "-"
                and info_candidate != outdated_candidate
            ):
                reasons.append(
                    f"候補版が一致しない (info={info_candidate}, outdated={outdated_candidate})"
                )
    return reasons


def classify_one(
    name: str,
    listed: set[str],
    info: dict[str, Any] | None,
    outdated: dict[str, Any] | None,
) -> tuple[str, str, str, str]:
    installed = installed_version(info, outdated)
    candidate = candidate_version(info, outdated)
    mismatches = mismatch_reasons(name, listed, info, outdated)
    if mismatches:
        return installed, candidate, "要確認", "、".join(mismatches)

    assert info is not None
    if info.get("deprecated") is True or info.get("disabled") is True:
        flags = []
        if info.get("deprecated") is True:
            flags.append("deprecated")
        if info.get("disabled") is True:
            flags.append("disabled")
        return installed, candidate, "非推奨または無効", f"{' と '.join(flags)}。{replacement_text(info)}"

    if name in USER_TIMED_CASKS:
        label = "Codex" if name == "codex" else "Claude Code"
        return installed, candidate, "利用者判断", f"{label} の更新時期は利用者が決める"

    if info.get("auto_updates") is True:
        return installed, candidate, "自動更新", "auto_updates: true。アプリ自身の更新に任せる"

    reasons = review_reasons(info)
    if reasons:
        return installed, candidate, "個別確認", "、".join(reasons)

    if outdated is not None:
        return (
            installed,
            candidate,
            "手動確認候補",
            "公式の固定バージョンと SHA-256。旧版のアンインストール、展開用依存、配布元は手動確認",
        )
    info_installed = text_or_dash(info.get("installed"))
    info_candidate = text_or_dash(info.get("version"))
    if info.get("outdated") is True or info_installed != info_candidate:
        return (
            installed,
            candidate,
            "要確認",
            "brew outdated に出ないが導入版と候補版が異なる",
        )
    return installed, candidate, "最新", "通常の brew outdated に出ない"


def classify(
    listed_names: list[str],
    info_by_name: dict[str, dict[str, Any]],
    outdated_by_name: dict[str, dict[str, Any]],
) -> list[tuple[str, str, str, str, str]]:
    listed = set(listed_names)
    names = sorted(listed | set(info_by_name) | set(outdated_by_name))
    rows: list[tuple[str, str, str, str, str]] = []
    for name in names:
        installed, candidate, handling, reason = classify_one(
            name,
            listed,
            info_by_name.get(name),
            outdated_by_name.get(name),
        )
        rows.append((name, installed, candidate, handling, reason))
    return rows


def render(rows: list[tuple[str, str, str, str, str]]) -> str:
    lines = ["name\tinstalled\tcandidate\thandling\treason"]
    if not rows:
        lines.append("Cask なし")
        return "\n".join(lines) + "\n"
    for row in rows:
        lines.append("\t".join(row))
    return "\n".join(lines) + "\n"


def collect(brew: str) -> tuple[list[str], dict[str, dict[str, Any]], dict[str, dict[str, Any]]]:
    listed = parse_list(run_brew(brew, LIST_ARGS))
    info_command = "brew info --cask --installed --json=v2"
    outdated_command = "brew outdated --cask --json=v2"
    info = index_casks(parse_json_object(run_brew(brew, INFO_ARGS), info_command), info_command)
    outdated = index_casks(
        parse_json_object(run_brew(brew, OUTDATED_ARGS), outdated_command),
        outdated_command,
    )
    return listed, info, outdated


def main(argv: list[str]) -> int:
    if argv[1:] == ["--help"] or argv[1:] == ["-h"]:
        sys.stdout.write(
            "使い方: classify_casks.py\n"
            "brew list --cask -1、brew info --cask --installed --json=v2、"
            "brew outdated --cask --json=v2 を照合し、Cask の扱いを表示する。\n"
        )
        return 0
    if argv[1:]:
        sys.stderr.write("classify_casks.py: 引数は受け付けない\n")
        return 2

    brew = shutil.which("brew")
    if brew is None:
        sys.stderr.write("classify_casks.py: PATH に brew がない\n")
        return 1

    try:
        listed, info, outdated = collect(brew)
        rows = classify(listed, info, outdated)
    except FetchError as exc:
        sys.stderr.write(f"classify_casks.py: {exc}\n")
        return 1

    sys.stdout.write(render(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
