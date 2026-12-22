"""Check the usage-example record in an explicitly requested co-dev handoff."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile

PROMPT = "co-dev 引き渡し"
CANCEL_PROMPT = "co-dev 引き渡し中止"
CANCEL_CONTEXT = "このターンの co-dev 引き渡し検査を中止しました。利用例の試行・記録や引き渡しの合意確認を進めず、中止したことを伝えてください。"
# ターン識別子のキーは runtime ごとに違う。どちらの値も、Stop hook による再開後や
# 実行中の追加入力では変わらない。
TURN_KEYS = {"codex": "turn_id", "claude": "prompt_id"}
HEADING = "### 利用例の確認"
REQUIRED = {
    "期待どおり": ("操作", "期待", "観察"),
    "期待未達": ("操作", "期待", "観察"),
    "未確認": ("対象", "理由", "未確認範囲"),
}
CONTEXT = """co-dev の引き渡し前の確認を進めてください。着手時に合意した利用例を普段の入口で試し、同じ対象と変更状態で既に試していればその観察結果を使ってください。既存の操作権限と承認を維持してください。
最終応答に「### 利用例の確認」見出しを一つ置き、各項目を「- 項目名: 値」で書いてください。「判定」は「期待どおり」「期待未達」「未確認」のいずれかです。実行済みなら「操作」「期待」「観察」を、実行不能なら「対象」「理由」「未確認範囲」を記録してください。「観察」の実出力は項目の直後のコードフェンスにも書けます。
期待未達時は既存の修正・再確認または相談の手順に従ってください。記録の検査結果と引き渡しの合意は別です。"""
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
FIELD = re.compile(r"^- (判定|操作|期待|観察|対象|理由|未確認範囲)[:：]\s*(.*)$")


def check_record(message):
    """Return the recorded verdict or a diagnostic for the missing record."""
    fields = {}
    headings = 0
    in_record = False
    fence = ""
    observation = None
    after_observation = False
    for line in message.splitlines():
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not marker[2].strip():
                if observation and not fields["観察"]:
                    fields["観察"] = "\n".join(observation).strip()
                fence = ""
                observation = None
            elif observation is not None:
                observation.append(line)
            continue
        if marker:
            fence = marker[1]
            observation = [] if after_observation else None
            after_observation = False
            continue

        if line.strip() == HEADING:
            headings += 1
            in_record = True
        elif re.match(r"^ {0,3}#{1,6}\s", line):
            in_record = False

        field = FIELD.fullmatch(line) if in_record else None
        if field:
            label, value = field.groups()
            if label in fields:
                return None, f"「{label}」が重複しています。"
            fields[label] = value.strip()
        if line.strip():
            after_observation = field is not None and field[1] == "観察"

    if headings != 1:
        return None, f"最終応答に「{HEADING[4:]}」の見出しを一つ記載してください。"
    verdict = fields.get("判定")
    if verdict not in REQUIRED:
        return None, "「判定」に期待どおり・期待未達・未確認のいずれかを記載してください。"
    missing = [label for label in REQUIRED[verdict]
               if fields.get(label, "") in ("", "...", "…", "未記入")]
    if missing:
        return None, "記録が不足しています。補う項目: " + "、".join(missing)
    return verdict, None


def marker_path(event, runtime):
    # IDs scope the marker to a single turn. Keep raw identifiers out of paths.
    turn_key = TURN_KEYS[runtime]
    ids = (event["session_id"], event[turn_key])
    if not all(isinstance(value, str) and value for value in ids):
        raise KeyError(f"session_id and {turn_key} must be nonempty strings")
    key = json.dumps(ids).encode()
    name = hashlib.sha256(key).hexdigest()
    directory = Path(tempfile.gettempdir()) / f"{runtime}-co-dev-handoff-{os.getuid()}"
    return directory / name


def ensure_private(directory, *, create=False):
    if create:
        directory.mkdir(mode=0o700, exist_ok=True)
    metadata = directory.lstat()
    if (not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid()
            or stat.S_IMODE(metadata.st_mode) != 0o700):
        raise OSError("handoff state directory is not private")


def emit(**data):
    print(json.dumps(data, ensure_ascii=False))


def cancel_handoff(event, runtime):
    context = {"hookEventName": "UserPromptSubmit", "additionalContext": CANCEL_CONTEXT}
    try:
        path = marker_path(event, runtime)
        ensure_private(path.parent)
        # Stop checks this marker before inspecting the retry state.
        path.unlink()
        path.with_suffix(".retried").unlink(missing_ok=True)
    except (FileNotFoundError, NotADirectoryError):
        return
    except (OSError, KeyError):
        context["additionalContext"] = (
            "ユーザーが co-dev 引き渡しの中止を求めています。利用例の試行・記録を止めてください。"
        )
        emit(hookSpecificOutput=context,
             systemMessage="co-dev の検査状態を解除できませんでした。ターンの中断には Esc を使ってください。")
        return
    emit(hookSpecificOutput=context)


def handle_user_prompt(event, runtime):
    if event.get("agent_id"):
        return
    prompt = (event.get("prompt") or "").strip()
    if prompt == CANCEL_PROMPT:
        cancel_handoff(event, runtime)
        return
    if prompt != PROMPT:
        return
    path = marker_path(event, runtime)
    ensure_private(path.parent, create=True)
    # A replay of the same input must not reset an already-used retry.
    try:
        with path.open("x"):
            pass
    except FileExistsError:
        pass
    emit(hookSpecificOutput={"hookEventName": "UserPromptSubmit",
                             "additionalContext": CONTEXT})


def inspect_stop(event, runtime):
    if not event.get("session_id") or not event.get(TURN_KEYS[runtime]):
        return
    path = marker_path(event, runtime)
    try:
        metadata = path.lstat()
    except (FileNotFoundError, NotADirectoryError):
        return
    ensure_private(path.parent)
    if not stat.S_ISREG(metadata.st_mode):
        raise OSError("handoff marker is not a regular file")

    verdict, problem = check_record(event.get("last_assistant_message") or "")
    if verdict:
        emit(systemMessage=f"記録を確認（{verdict}）")
        return

    # Track this hook's retry independently from other Stop hooks.
    try:
        with path.with_suffix(".retried").open("x"):
            pass
    except FileExistsError:
        emit(systemMessage=f"co-dev 引き渡しの検査未通過。{problem}")
        return
    emit(decision="block", reason=f"{problem}\n{CONTEXT}")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        # 既定の exit 2 は hook ではブロックになり、配線の誤りだけで全プロンプトが止まる。
        self.exit(1, f"{self.prog}: {message}\n")


def main():
    parser = Parser(description=__doc__)
    parser.add_argument("--runtime", required=True, choices=sorted(TURN_KEYS))
    runtime = parser.parse_args().runtime
    event = json.load(sys.stdin)
    action = event.get("hook_event_name")
    try:
        if action == "UserPromptSubmit":
            handle_user_prompt(event, runtime)
        elif action == "Stop":
            inspect_stop(event, runtime)
    except (OSError, KeyError):
        message = "co-dev 引き渡しの検査未通過。検査用の状態を利用できません。"
        if action == "UserPromptSubmit":
            emit(decision="block", reason=message)
        else:
            emit(systemMessage=message)


if __name__ == "__main__":
    main()
