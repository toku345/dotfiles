"""Collect and validate the complete mise inventory before deriving Issue changes."""

import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time
import tomllib
from datetime import datetime, timedelta, timezone

ROOT = Path("private_dot_config/mise")
UTC = timezone.utc
AGE = timedelta(hours=48)
RESTART = "Actions の Run workflow から main で新しく実行してください。"
RUN_KEYS = ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT", "GITHUB_SHA")


class CollectionError(ValueError):
    """A diagnostic safe to show in the workflow summary."""


def require(ok, message):
    if not ok:
        raise CollectionError(message)


def version_key(name, version):
    if not isinstance(version, str) or len(version) > 128:
        return None
    if name == "java":
        match = re.fullmatch(r"temurin-(21)\.0\.([0-9]+)(?:\.([0-9]+))?\+([0-9]+)\.0\.LTS", version)
        return tuple(map(int, match.groups("0"))) if match else None
    if name == "aqua:jqlang/jq" and re.fullmatch(r"[0-9]+\.[0-9]+", version):
        version += ".0"
    if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        return tuple(map(int, version.split(".")))
    return None


def matches(version, request):
    return request == "latest" or version.startswith(request + ".")


def tool_requests(config):
    requests = {}
    for name, tool in config["tools"].items():
        request = tool.get("version") if isinstance(tool, dict) else tool
        require(isinstance(request, str) and request.strip(), f"{name}: バージョン指定が不正")
        requests[name] = request
    return requests


def inventory(root=None):
    root = root or ROOT
    config = tomllib.loads((root / "config.toml").read_text())
    lock = tomllib.loads((root / "mise.lock").read_text())
    require(config["settings"]["minimum_release_age"] == "48h" and lock["lockfile_version"] == 3,
            "48h 設定と lock 形式 v3 が必要です")
    tools = tool_requests(config)
    require(tools and tools.keys() == lock["tools"].keys(), "config と lock の対象が不一致")
    result = {}
    for name, request in tools.items():
        entry, = lock["tools"][name]
        old = entry["version"]
        require(re.fullmatch(r"[a-z][a-z0-9:/._-]*", name)
                and entry["specifiers"] == [request] and version_key(name, old)
                and matches(old, request), f"{name}: 要求または固定版が不正")
        result[name] = (request, old)
    return result


def select(name, request, rows, latest):
    require(isinstance(rows, list) and rows, "空または不正な一覧")
    winners = []
    best = None
    skipped = 0
    for row in rows:
        require(isinstance(row, dict) and isinstance(row.get("version"), str)
                and type(row.get("prerelease", False)) is bool, "一覧の形式が不正")
        version = row["version"]
        if row.get("prerelease") or re.search(r"-(dev|rc|preview|alpha|beta)", version, re.I):
            continue
        key = version_key(name, version)
        if key is None:
            skipped += 1
            continue
        if not matches(version, request):
            continue
        if best is None or key > best:
            best, winners = key, [row]
        elif key == best:
            winners.append(row)
    require(best is not None and len(winners) == 1, "最高安定版を一意に決定できません")
    winner = winners[0]
    require(winner["version"] == latest, "一覧と latest が不一致または未対応の形式")
    return winner, skipped


def release_time(value):
    try:
        if not isinstance(value, str):
            raise ValueError
        if re.fullmatch(r"\d{4}-\d\d-\d\d", value):
            return datetime.fromisoformat(value).replace(tzinfo=UTC) + timedelta(hours=36)
        if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)?", value):
            raise ValueError
        date = datetime.fromisoformat(value)
        if date.tzinfo is None:
            return date.replace(tzinfo=UTC) + timedelta(hours=12)
        return date.astimezone(UTC)
    except (ValueError, OverflowError):
        raise CollectionError("公開日時が欠落または不正") from None


def validate(data, tools, now):
    require(isinstance(data, dict) and data.get("run") == [os.environ[k] for k in RUN_KEYS],
            "実行情報が不一致です。" + RESTART)
    started = datetime.fromisoformat(data["started"])
    require(started.tzinfo == UTC and -timedelta(minutes=2) <= now - started < timedelta(hours=1),
            "収集時刻が不正または期限切れです。" + RESTART)
    rows = data["rows"]
    require(isinstance(rows, list) and len(rows) == len(tools), "対象件数が不一致")
    seen, candidates, pending = set(), [], {}
    for row in rows:
        require(isinstance(row, list) and len(row) == 5, "収集結果の形式が不正")
        name, old, new, latest, date = row
        require(name in tools and name not in seen, "未知または重複したツール")
        seen.add(name)
        request, locked = tools[name]
        key = version_key(name, new)
        require(old == locked and key and new == latest and matches(new, request),
                f"{name}: 固定版・要求・選出版が不一致")
        require(date is None or (isinstance(date, str) and len(date) <= 64), f"{name}: 日時形式が不正")
        if new == old:
            continue
        require(key > version_key(name, old),
                f"{name}: 固定版が待機期間中、上流から削除、または同順位の別表記")
        try:
            boundary = release_time(date) + AGE
        except CollectionError as error:
            raise CollectionError(f"{name}: {error}") from None
        if started <= boundary:
            pending[name] = boundary
        candidates.append((name, old, new))
    if pending:
        retry = max(pending.values()).replace(second=0, microsecond=0) + timedelta(minutes=1)
        jst = retry.astimezone(timezone(timedelta(hours=9)))
        raise CollectionError(
            f"48時間未確認（{', '.join(pending)}）。通知全体を保留。再実行の目安 "
            f"{jst:%Y-%m-%d %H:%M} JST / {retry:%Y-%m-%d %H:%M} UTC。{RESTART}")
    return sorted(candidates)


def execute(command, env, cwd, deadline):
    remaining = deadline - time.monotonic()
    require(remaining > 0, "収集全体が時間切れ")
    with subprocess.Popen(command, env=env, cwd=cwd, start_new_session=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        try:
            out, err = process.communicate(timeout=min(remaining, 60))
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            raise CollectionError("取得が時間切れ") from None
        require(process.returncode == 0, f"取得失敗（終了コード {process.returncode}）")
        require(not re.search(rb"\b(warn(?:ing)?|error|403|429|timeout|partial|incomplete|DNS)\b"
                              rb"|timed out|connection refused|failed to", err, re.I),
                "取得時に警告または通信エラー")
        return out.decode().removesuffix("\n")


def probe(name, request, run):
    target = name if request == "latest" else f"{name}@{request}"
    age = ["--minimum-release-age", "48h"]

    def checked(args):
        try:
            return run(args)
        except CollectionError as error:
            raise CollectionError(f"mise {args[0]}: {error}") from None

    raw = checked(["ls-remote", "--json", "--no-versions-host", "--strict-metadata", *age, target])
    latest = checked(["latest", target, *age])
    winner, skipped = select(name, request, json.loads(raw), latest)
    return [winner["version"], latest, winner.get("created_at")], skipped


def collect():
    started = datetime.now(UTC)
    deadline = time.monotonic() + 300
    data = dict(started=started.isoformat(), run=[os.environ[k] for k in RUN_KEYS], rows=[])
    notes = []
    mise = str(Path(os.environ["RUNNER_TEMP"]) / "mise")
    with tempfile.TemporaryDirectory() as tmp:
        config = Path(tmp) / "config"
        config.mkdir()
        hashes = {}
        for filename in ("config.toml", "mise.lock"):
            content = (ROOT / filename).read_bytes()
            hashes[filename] = hashlib.sha256(content).digest()
            (config / filename).write_bytes(content)
        tools = inventory(config)
        env = dict(HOME=tmp, TMPDIR=tmp, PATH=os.environ["PATH"], GH_TOKEN=os.environ["GH_TOKEN"],
                   NO_COLOR="1", MISE_CONFIG_DIR=str(config), MISE_USE_VERSIONS_HOST="false",
                   MISE_CACHE_DIR=tmp + "/cache", MISE_STATE_DIR=tmp + "/state", MISE_DATA_DIR=tmp + "/data")
        try:
            execute(["gh", "auth", "status"], env, tmp, deadline)
        except CollectionError as error:
            raise CollectionError(f"GitHub 認証: {error}") from None
        for name, (request, old) in tools.items():
            try:
                result, skipped = probe(name, request, lambda args: execute(
                    [mise, *args], env, tmp, deadline))
            except (json.JSONDecodeError, UnicodeError):
                raise CollectionError(f"{name}: 取得データの形式が不正") from None
            except CollectionError as error:
                raise CollectionError(f"{name}: {error}") from None
            data["rows"].append([name, old, *result])
            if skipped:
                notes.append(f"{name} 未対応形式 {skipped} 件を除外")
        for filename, digest in hashes.items():
            for root in (ROOT, config):
                require(hashlib.sha256((root / filename).read_bytes()).digest() == digest,
                        f"{filename} が変更されました")
    require(time.monotonic() <= deadline, "収集全体が時間切れ")
    validate(data, tools, datetime.now(UTC))
    return data, notes
