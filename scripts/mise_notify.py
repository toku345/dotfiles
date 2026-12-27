"""Preview or publish mise version candidates. Run from the repository root."""

import argparse
import hashlib
import json
import os
import re
import subprocess
import time
from datetime import datetime, timezone

if __package__:
    from . import mise_candidates as source
else:
    import mise_candidates as source

REPO = "toku345/dotfiles"
OWNER = "toku345"
BOT = "github-actions[bot]"
START = "<!-- mise-update-notify:v1 -->"
END = "<!-- /mise-update-notify -->"
TITLE = "mise 管理ツールの更新候補"
Candidate = tuple[str, str, str]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def normalize(rows) -> list[Candidate]:
    require(isinstance(rows, list), "候補の配列が必要")
    result = []
    seen = set()
    for row in rows:
        require(isinstance(row, (list, tuple)) and len(row) == 3, "候補の形式が不正")
        name, old, new = row
        require(all(isinstance(x, str) and re.fullmatch(r"[a-zA-Z0-9./:+_-]{1,128}", x)
                    for x in row), "ツール名または版の形式が不正")
        require(old != new and name not in seen, "同一版または重複した候補")
        seen.add(name)
        result.append((name, old, new))
    return sorted(result)


def api(path, method="GET", **payload):
    cmd = ["gh", "api", "--method", method, f"repos/{REPO}/{path}"]
    if payload:
        cmd += ["--input", "-"]
    response = subprocess.run(cmd, input=json.dumps(payload) if payload else None,
                              stdout=subprocess.PIPE, text=True, check=True)
    return json.loads(response.stdout)


def pages(path):
    page = 1
    while True:
        items = api(f"{path}{'&' if '?' in path else '?'}per_page=100&page={page}")
        require(isinstance(items, list), "GitHub API の一覧が不正")
        yield from items
        if len(items) < 100:
            return
        page += 1


def find_issue():
    opened, closed = [], []
    for issue in pages("issues?state=all&creator=github-actions%5Bbot%5D"):
        if "pull_request" in issue or issue["user"]["login"] != BOT:
            continue
        body = issue["body"] or ""
        if "<!-- mise-update-notify:" not in body:
            require(not issue["title"].startswith(TITLE) and END not in body,
                    "通知 Issue の識別情報がありません")
            continue
        (opened if issue["state"] == "open" else closed).append(issue)
    require(len(opened) <= 1, "通知 Issue が複数開いています")
    return max(opened or closed, key=lambda i: i["number"], default=None)


def split_body(body):
    require(body.count(START) == body.count(END) == 1, "通知 Issue の区切りが不正")
    prefix, rest = body.split(START)
    block, suffix = rest.split(END)
    state = block.strip().split("\n", 1)[0].strip()
    require(state.startswith("<!-- candidates:") and state.endswith(" -->"), "比較情報が不正")
    return prefix, normalize(json.loads(state[len("<!-- candidates:"):-4])), suffix


def table(rows):
    return "\n".join(f"| `{name}` | `{old}` | `{new}` |" for name, old, new in rows)


def render(rows, sha, run):
    title = f"{TITLE}があります（{len(rows)}件）" if rows else f"{TITLE}はありません"
    details = ("| ツール | 現在 | 更新候補 |\n|---|---|---|\n" + table(rows)
               if rows else "今回の確認では更新候補はありません。")
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    url = f"https://github.com/{REPO}"
    return title, f"""{START}
<!-- candidates:{json.dumps(rows)} -->
{details}

dotfiles で Codex の `$tool-update` または Claude Code の `/tool-update` を実行してください。
候補は mise のメタデータに基づきます。実際の公開日時、リリースノート、更新可否はそのときに確認します。
対応を終えたら手動で閉じてください。本文は自動更新専用です。メモは Issue コメントに残してください。

最終変更 {timestamp} · [対象 {sha[:8]}]({url}/commit/{sha}) · [実行結果]({url}/actions/runs/{run})
{END}"""


def changes(previous, rows):
    lines = []
    for label, items in [("追加", set(rows) - set(previous)), ("終了", set(previous) - set(rows))]:
        for name, old, new in sorted(items):
            lines.append(f"- {label}　`{name}` {old} → {new}")
    if not rows:
        lines.append("現在、更新候補はありません。")
    return "\n".join(lines)


def check_main(sha):
    require(api("commits/main")["sha"] == sha, "main が進みました。" + source.RESTART)


def write(path, method, sha, **payload):
    check_main(sha)
    return api(path, method, **payload)


def pending_change(path, body):
    # A successful PATCH advances the body revision. Until then the most
    # recent bot comment for this revision is what readers have been told.
    revision = hashlib.sha256(body.strip().encode()).hexdigest()
    marker = f"<!-- mise-change:{revision} "
    pending = None
    for comment in pages(path + "/comments"):
        if comment["user"]["login"] != BOT or not comment["body"].startswith(marker):
            continue
        header = comment["body"].splitlines()[0]
        require(header.endswith(" -->"), "変更コメントが不正")
        if pending is None or comment["id"] > pending[0]:
            pending = comment["id"], normalize(json.loads(header[len(marker):-4]))
    return marker, pending


def notify(rows, sha, run, publish):
    check_main(sha)
    issue = find_issue()
    opened = issue and issue["state"] == "open"
    announced = []
    if issue:
        prefix, previous, suffix = split_body(issue["body"])
        if opened:
            require(not (prefix.strip() or suffix.strip()),
                    "本文の自動更新欄外に追記があります。メモをコメントに移してください。")
        path = f"issues/{issue['number']}"
        marker, pending = pending_change(path, issue["body"])
        announced = pending[1] if pending else previous

    title, body = render(rows, sha, run)
    comment = None
    if opened:
        assigned = OWNER in {a["login"] for a in issue["assignees"]}
        if rows == previous and not pending:
            if assigned:
                return "候補に変更はありません。"
            action = "担当者を復旧"
            title, body = issue["title"], issue["body"]
        else:
            action = "更新"
            if rows != announced:
                label = "訂正：前回の通知後に候補が変わりました。" if pending else "更新候補が変わりました。"
                comment = f"{marker}{json.dumps(rows)} -->\n{label}\n\n{changes(announced, rows)}"
    else:
        if not set(rows).difference(announced):
            return "新しい更新候補はありません。"
        action = "新規作成"

    if not publish:
        preview = f"プレビュー（{action}）\n\n## {title}\n\n{body}"
        if comment:
            preview += "\n\n### 投稿予定のコメント\n\n" + comment
        return preview

    if not opened:
        created = write("issues", "POST", sha, title=title, body=body, assignees=[OWNER])
        path = f"issues/{created['number']}"
    else:
        require(api(path)["updated_at"] == issue["updated_at"], "Issue が変更されました")
        if not assigned:
            write(path + "/assignees", "POST", sha, assignees=[OWNER])
        if pending or previous != rows:
            if comment:
                posted = write(path + "/comments", "POST", sha, body=comment)
                comment_id = posted["id"]
                saved = api(f"issues/comments/{comment_id}")
                require(saved["body"] == comment and saved["user"]["login"] == BOT,
                        "コメントを確認できません")
            else:
                comment_id = pending[0]
            body = body.replace(END, f"<!-- applied:{comment_id} -->\n{END}")
            check_main(sha)
            latest = api(path)
            require(latest["state"] == "open" and latest["body"] == issue["body"]
                    and latest["title"] == issue["title"], "更新中に Issue が変更されました")
            api(path, "PATCH", title=title, body=body)

    saved = api(path)
    require(saved["state"] == "open" and saved["user"]["login"] == BOT
            and saved["body"] == body and saved["title"] == title
            and OWNER in {a["login"] for a in saved["assignees"]},
            "Issue の内容または担当者を確認できません。" + source.RESTART)
    return f"{action}　[#{saved['number']}]({saved['html_url']})"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["collect", "preview", "publish"])
    mode = parser.parse_args().mode
    require(os.environ["GITHUB_REPOSITORY"] == REPO and os.environ["GITHUB_REF"] == "refs/heads/main",
            "本家 main のみ対応")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        try:
            if mode == "collect":
                start = time.monotonic()
                data, notes = source.collect()
                with open(os.environ["GITHUB_OUTPUT"], "a") as out:
                    print("candidates=" + json.dumps(data), file=out)
                print(f"対象 {len(data['rows'])} 件、収集 {time.monotonic()-start:.1f} 秒", file=summary)
                for note in notes:
                    print(f"- {note}", file=summary)
                return
            data = json.loads(os.environ["CANDIDATES"])
            rows = normalize(source.validate(data, source.inventory(), datetime.now(timezone.utc)))
        except source.CollectionError as error:
            print(f"通知を中断しました。{error}", file=summary)
            raise SystemExit(1) from None
        except (ValueError, KeyError, TypeError, OSError, OverflowError):
            print("収集・検証に失敗しました。入力と実行環境を確認してください。", file=summary)
            raise SystemExit(1) from None
        try:
            result = notify(rows, os.environ["GITHUB_SHA"], os.environ["GITHUB_RUN_ID"],
                            mode == "publish")
        except ValueError as error:
            print(f"通知を中断しました。{error}", file=summary)
            raise SystemExit(1) from None
        if mode == "preview":
            print("### 全ツールの照合結果", file=summary)
            print("| ツール | 現在 | 選出版 |\n|---|---|---|", file=summary)
            print(table(sorted(row[:3] for row in data["rows"])), file=summary)
            print(file=summary)
        print(result, file=summary)


if __name__ == "__main__":
    main()
