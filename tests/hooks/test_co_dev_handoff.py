"""Exercise the subprocess interface used by the project co-dev hooks."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
# 各 runtime の sandbox が書き込みを防ぐのは自分の hooks ディレクトリだけなので、同じ本体を両方に置く。
HOOKS = {runtime: ROOT / f".{runtime}/hooks/co-dev-handoff.py" for runtime in ("claude", "codex")}
PROMPT = "co-dev 引き渡し"
CANCEL_PROMPT = "co-dev 引き渡し中止"
RECORD = """### 利用例の確認
- 判定: 期待どおり
- 操作: ./greet
- 期待: Bonjour
- 観察: Bonjour、終了コード 0"""


class HandoffTest:
    """共通のケース。runtime・ターン識別子のキー・配線はサブクラスで指定する。"""

    RUNTIME = TURN_KEY = CONFIG = CONFIG_CWD = None

    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory())
        self.env = {**os.environ, "TMPDIR": temp, "CLAUDE_PROJECT_DIR": str(ROOT)}

    def event(self, action, fields):
        # ケース中の turn_id は、runtime ごとのキーに読み替えて渡す。
        fields = dict(fields)
        turn = fields.pop("turn_id", "turn")
        return {"hook_event_name": action, "session_id": "session",
                self.TURN_KEY: turn, **fields}

    def hooks(self):
        return json.loads((ROOT / self.CONFIG).read_text())["hooks"]

    def invoke(self, action, **fields):
        run = subprocess.run(
            [sys.executable, "-B", str(HOOKS[self.RUNTIME]), "--runtime", self.RUNTIME],
            input=json.dumps(self.event(action, fields)), text=True,
            capture_output=True, check=True, env=self.env,
        )
        return json.loads(run.stdout) if run.stdout else {}

    def arm(self, **fields):
        return self.invoke("UserPromptSubmit", **{"prompt": PROMPT, **fields})

    def stop(self, message=RECORD, **fields):
        return self.invoke("Stop", last_assistant_message=message, **fields)

    def cancel(self, **fields):
        return self.invoke("UserPromptSubmit", prompt=CANCEL_PROMPT, **fields)

    def test_config_wires_both_events(self):
        hooks = self.hooks()
        for event in ("UserPromptSubmit", "Stop"):
            commands = [hook["command"] for group in hooks[event]
                        for hook in group["hooks"]]
            wired = [cmd for cmd in commands if "co-dev-handoff.py" in cmd]
            self.assertEqual(len(wired), 1)
            self.assertIn(f"--runtime {self.RUNTIME}", wired[0])
            self.assertIn(f"/.{self.RUNTIME}/hooks/co-dev-handoff.py", wired[0])

    def test_configured_commands_do_not_block_when_the_script_is_missing(self):
        project = Path(self.env["TMPDIR"]) / "project"
        project.mkdir()
        subprocess.run(["git", "init", "-q", str(project)], check=True)
        hooks = self.hooks()
        for action in ("UserPromptSubmit", "Stop"):
            command, = (hook["command"] for group in hooks[action]
                        for hook in group["hooks"] if "co-dev-handoff.py" in hook["command"])
            with self.subTest(action=action):
                run = subprocess.run(
                    ["/bin/sh", "-c", command], input="{}", text=True, capture_output=True,
                    cwd=project, env={**self.env, "CLAUDE_PROJECT_DIR": str(project)},
                )
                # exit 2 はブロックになり、全プロンプトが拒否される。
                self.assertEqual((run.returncode, run.stdout), (1, ""))
                self.assertIn("co-dev-handoff.py", run.stderr)

    def test_configured_commands_skip_only_when_python_is_unavailable(self):
        hooks = self.hooks()
        bin_dir = Path(self.env["TMPDIR"]) / "bin"
        bin_dir.mkdir()
        (bin_dir / "git").symlink_to(shutil.which("git"))
        python = bin_dir / "python3"
        for action in ("UserPromptSubmit", "Stop"):
            command, = (hook["command"] for group in hooks[action]
                        for hook in group["hooks"] if "co-dev-handoff.py" in hook["command"])
            event = self.event(action, {"prompt": PROMPT, "last_assistant_message": RECORD})
            with self.subTest(action=action):
                args = ["/bin/sh", "-c", command]
                kwargs = dict(input=json.dumps(event), text=True, capture_output=True,
                              cwd=ROOT / self.CONFIG_CWD, env={**self.env, "PATH": str(bin_dir)})
                missing = subprocess.run(args, **kwargs)
                self.assertEqual((missing.returncode, missing.stdout, missing.stderr), (0, "", ""))
                python.symlink_to(sys.executable)
                try:
                    result = subprocess.run(args, **kwargs, check=True)
                    output = json.loads(result.stdout)
                    if action == "UserPromptSubmit":
                        self.assertIn("hookSpecificOutput", output)
                    else:
                        self.assertEqual(output["systemMessage"], "記録を確認（期待どおり）")
                finally:
                    python.unlink()

    def test_explicit_input_arms_only_its_own_turn_and_session(self):
        self.assertEqual(self.arm(prompt="co-dev 引き渡しについて質問"), {})
        self.assertEqual(self.arm(agent_id="subagent"), {})
        self.assertEqual(self.stop(), {})
        self.assertIn("hookSpecificOutput", self.arm(prompt=f" {PROMPT}\n"))
        self.assertEqual(self.stop(turn_id="later"), {})
        self.assertEqual(self.stop(session_id="parallel"), {})
        self.assertEqual(self.stop()["systemMessage"], "記録を確認（期待どおり）")

    def test_cancel_disarms_only_the_matching_turn(self):
        self.assertEqual(self.cancel(), {})
        self.assertEqual(self.stop(), {})
        self.arm()
        self.assertEqual(self.cancel(agent_id="subagent"), {})
        self.assertEqual(self.cancel(session_id="parallel"), {})
        self.assertEqual(self.cancel(turn_id="later"), {})
        self.assertEqual(self.stop()["systemMessage"], "記録を確認（期待どおり）")
        cancellation = self.cancel()["hookSpecificOutput"]["additionalContext"]
        self.assertIn("中止しました", cancellation)
        self.assertEqual(self.stop("引き渡しを中止しました。"), {})
        self.assertEqual(self.stop(RECORD), {})
        self.assertEqual(self.cancel(), {})

    def test_cancel_after_retry_allows_an_explicit_restart(self):
        self.arm()
        self.assertEqual(self.stop(None)["decision"], "block")
        self.assertIn("hookSpecificOutput", self.cancel())
        self.assertEqual(self.stop(None, stop_hook_active=True), {})
        self.arm()
        self.assertEqual(self.stop(None)["decision"], "block")

    def test_all_verdicts_and_fenced_output(self):
        self.arm()
        examples = {
            "期待どおり": RECORD.replace("Bonjour、終了コード 0", "\n```text\nBonjour\n```"),
            "期待未達": RECORD.replace("期待どおり", "期待未達").replace(
                "Bonjour、終了コード 0", "Hello、終了コード 0"
            ),
            "未確認": """### 利用例の確認
- 判定: 未確認
- 対象: ./greet
- 理由: 実行権限がない
- 未確認範囲: 実行時の表示""",
        }
        for verdict, record in examples.items():
            with self.subTest(verdict=verdict):
                self.assertEqual(self.stop(record)["systemMessage"], f"記録を確認（{verdict}）")

    def test_asks_once_and_rechecks_the_actual_final_response(self):
        self.arm()
        self.assertEqual(self.stop()["systemMessage"], "記録を確認（期待どおり）")
        first = self.stop("観察が未記録です。", stop_hook_active=True)
        self.assertEqual(first["decision"], "block")
        self.arm()
        second = self.stop("まだ不足しています。", stop_hook_active=True)
        self.assertIn("検査未通過", second["systemMessage"])
        self.assertNotIn("decision", second)
        self.assertEqual(self.stop()["systemMessage"], "記録を確認（期待どおり）")

    def test_missing_blank_and_duplicate_records_are_rejected(self):
        for i, message in enumerate((
            None,
            RECORD.replace("Bonjour、終了コード 0", ""),
            RECORD + "\n- 観察: duplicate",
            RECORD + "\n" + RECORD,
            f"```markdown\n{RECORD}\n```",
            RECORD.replace("Bonjour、終了コード 0", "\n```\n"),
        )):
            with self.subTest(message=message):
                self.arm(turn_id=str(i))
                self.assertEqual(self.stop(message, turn_id=str(i))["decision"], "block")

    def test_cannot_arm_when_state_path_is_unavailable(self):
        state = Path(self.env["TMPDIR"]) / f"{self.RUNTIME}-co-dev-handoff-{os.getuid()}"
        state.touch()
        self.assertEqual(self.arm()["decision"], "block")
        self.assertEqual(self.stop(), {})

    def test_missing_turn_id_cannot_arm_or_block_unrelated_turn(self):
        self.assertEqual(self.arm(turn_id=None)["decision"], "block")
        self.assertEqual(self.stop(turn_id=None), {})


class CodexHandoffTest(HandoffTest, unittest.TestCase):
    RUNTIME, TURN_KEY, CONFIG, CONFIG_CWD = "codex", "turn_id", ".codex/hooks.json", ".codex"

    def test_project_stop_hooks_keep_verify_first(self):
        self.assertIn("verify-on-stop.sh", self.hooks()["Stop"][0]["hooks"][0]["command"])


class ClaudeHandoffTest(HandoffTest, unittest.TestCase):
    RUNTIME, TURN_KEY, CONFIG, CONFIG_CWD = "claude", "prompt_id", ".claude/settings.json", ".claude"

    def test_shared_settings_wire_only_the_handoff_hook(self):
        commands = [hook["command"] for groups in self.hooks().values()
                    for group in groups for hook in group["hooks"]]
        self.assertEqual(len(commands), 2)
        self.assertTrue(all("co-dev-handoff.py" in cmd for cmd in commands))

    def test_turn_id_alone_does_not_arm_a_claude_turn(self):
        event = {"hook_event_name": "UserPromptSubmit", "session_id": "session",
                 "turn_id": "turn", "prompt": PROMPT}
        run = subprocess.run(
            [sys.executable, "-B", str(HOOKS["claude"]), "--runtime", "claude"],
            input=json.dumps(event), text=True, capture_output=True, check=True, env=self.env,
        )
        self.assertEqual(json.loads(run.stdout)["decision"], "block")


class HookScriptTest(unittest.TestCase):
    def test_both_copies_are_identical(self):
        self.assertEqual(HOOKS["claude"].read_bytes(), HOOKS["codex"].read_bytes())

    def test_argument_errors_do_not_block(self):
        for runtime, hook in HOOKS.items():
            for args in ([], ["--runtime", "other"]):
                with self.subTest(runtime=runtime, args=args):
                    run = subprocess.run([sys.executable, "-B", str(hook), *args], input="{}",
                                         text=True, capture_output=True)
                    self.assertEqual((run.returncode, run.stdout), (1, ""))
                    self.assertIn("--runtime", run.stderr)


if __name__ == "__main__":
    unittest.main()
