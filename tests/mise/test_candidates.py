import json
import os
from pathlib import Path
import sys
import tempfile
import time
import tomllib
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts import mise_candidates as c
from scripts import mise_notify as n

NOW = datetime(2026, 12, 26, 7, tzinfo=timezone.utc)
TOOLS = {"node": ("26", "26.13.1")}
RUN = ["123", "1", "head"]


def snapshot(date="2026-12-17", version="26.15.1", start=NOW):
    return dict(started=start.isoformat(), run=RUN.copy(),
                rows=[["node", "26.13.1", version, version, date]])


class GlobalInventory(unittest.TestCase):
    def test_string_and_table_requests_are_equivalent(self):
        config = tomllib.loads("""
            [tools]
            node = { postinstall = { when = "always", run = "echo a=b" }, version = "26" }
            python = "3.14"
        """)
        self.assertEqual(c.tool_requests(config), {"node": "26", "python": "3.14"})

    def test_invalid_requests_fail_before_lock_comparison(self):
        for tool in ({"postinstall": "true"}, {"version": 26}, {"version": " "}, ["26"]):
            with self.subTest(tool=tool), self.assertRaises(c.CollectionError):
                c.tool_requests({"tools": {"node": tool}})

    def test_gh_provides_credentials_but_is_not_managed_by_mise(self):
        root = Path(__file__).resolve().parents[2] / "private_dot_config/mise"
        # inventory checks that the config and lock contain the same tools.
        tools = c.inventory(root)
        self.assertTrue({"gh", "aqua:cli/cli"}.isdisjoint(tools), list(tools))
        config = tomllib.loads((root / "config.toml").read_text())
        self.assertEqual(config["settings"]["github"]["credential_command"],
                         'gh auth token --hostname "$MISE_CREDENTIAL_HOST"')


class Collection(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.summary = self.root / "summary"
        self.output = self.root / "output"
        self.enterContext(patch.dict(os.environ, dict(zip(c.RUN_KEYS, RUN)),
                                     RUNNER_TEMP=tmp.name, GH_TOKEN="mock", GITHUB_REPOSITORY=n.REPO,
                                     GITHUB_REF="refs/heads/main", GITHUB_OUTPUT=str(self.output),
                                     GITHUB_STEP_SUMMARY=str(self.summary)))

    def test_december_inventory(self):
        # Frozen requests, locks and selections from the 2026-12-26 comparison.
        samples = """node 26 26.13.1 26.15.1
python 3.14 3.14.10 3.14.11
ruby 3.4 3.4.13 3.4.13
java temurin-21 temurin-21.0.13.1+2.0.LTS temurin-21.0.13.1+2.0.LTS
zig 0.16 0.16.0 0.16.0
bun 1 1.4.5 1.5.0
deno 2 2.9.8 2.9.10
aqua:cli/cli latest 2.106.0 2.108.0
aqua:jqlang/jq latest 1.8.2 1.8.2
aqua:rhysd/actionlint latest 1.7.12 1.7.12
aqua:evilmartians/lefthook latest 2.2.4 2.3.3
aqua:suzuki-shunsuke/pinact latest 5.0.2 5.0.2
aqua:biomejs/biome latest 2.6.9 2.6.12
aqua:aquasecurity/trivy latest 0.76.2 0.77.0"""
        versions = {}
        config = ['[settings]', 'minimum_release_age="48h"', '[tools]']
        lock = ['lockfile_version=3']
        for line in samples.splitlines():
            name, req, old, new = line.split()
            config.append(f'"{name}"="{req}"')
            lock.extend([f'[[tools."{name}"]]', f'version="{old}"', f'specifiers=["{req}"]'])
            versions[name if req == "latest" else name+"@"+req] = new
        (self.root / "config.toml").write_text("\n".join(config))
        (self.root / "mise.lock").write_text("\n".join(lock))

        def fake(cmd, env, cwd, deadline):
            self.assertNotIn("GITHUB_OUTPUT", env)
            self.assertEqual(env["HOME"], cwd)
            self.assertEqual(env["MISE_USE_VERSIONS_HOST"], "false")
            if cmd[0] == "gh":
                return ""
            self.assertIn("48h", cmd)
            if cmd[1] == "latest":
                return versions[cmd[2]]
            self.assertEqual(cmd[1:5], ["ls-remote", "--json", "--no-versions-host", "--strict-metadata"])
            return json.dumps([dict(version=versions[cmd[-1]], created_at="2020-01-01")])

        with patch.object(c, "ROOT", self.root), patch.object(c, "execute", side_effect=fake) as run:
            data, notes = c.collect()
            self.assertEqual(len(data["rows"]), 14)
            self.assertEqual(len(c.validate(data, c.inventory(), datetime.now(c.UTC))), 8)
            self.assertEqual(run.call_count, 29)
            self.assertFalse(notes)

    def test_collect_rejects_auth_failure_mutation_and_hold(self):
        def fake(cmd, env, cwd, deadline):
            if cmd[0] == "gh":
                return ""
            if cmd[1] == "latest":
                return "26.15.1"
            if mutate:
                (Path(env["MISE_CONFIG_DIR"]) / "mise.lock").write_text("changed")
            return json.dumps([dict(version="26.15.1", created_at=datetime.now(c.UTC).isoformat())])

        for mutate, response, reason in [(False, c.CollectionError("認証失敗"), "認証"),
                                         (True, fake, "変更"), (False, fake, "再実行の目安")]:
            self.summary.write_text("")
            with patch.object(c, "inventory", return_value=TOOLS), \
                    patch.object(c, "execute", side_effect=response), \
                    patch.object(sys, "argv", ["notify", "collect"]), self.assertRaises(SystemExit):
                n.main()
            self.assertIn(reason, self.summary.read_text())
            self.assertFalse(self.output.exists())

    def test_preview_snapshot(self):
        os.environ["CANDIDATES"] = json.dumps(snapshot("2020-01-01", start=datetime.now(c.UTC)))
        with patch.object(c, "inventory", return_value=TOOLS), patch.object(n, "api", side_effect=[{"sha": "head"}, []]) as api, \
                patch.object(sys, "argv", ["notify", "preview"]):
            n.main()
        self.assertEqual(api.call_count, 2)
        self.assertIn("選出版 |\n|---", self.summary.read_text())
        self.assertIn("新規作成", self.summary.read_text())

    def test_select(self):
        rows = [dict(version=v) for v in ("26.10.0", "26.9.0", "260.1.1", "26.12.0-rc.0",
                                          "26.11-dev", "26.11.0-preview1", "strange")]
        rows.append(dict(version="26.11.0", prerelease=True))
        self.assertEqual(c.select("node", "26", rows, "26.10.0"), (rows[0], 1))
        for bad in ["", "26.9.0", "strange", "26.10.0\n26.9.0"]:
            with self.assertRaises(ValueError):
                c.select("node", "26", rows, bad)
        for bad in [[], {}, rows + rows, [None]]:
            with self.assertRaises(ValueError):
                c.select("node", "26", bad, "26.10.0")
        self.assertGreater(c.version_key("java", "temurin-21.0.13.1+2.0.LTS"),
                           c.version_key("java", "temurin-21.0.13+9.0.LTS"))
        with self.assertRaises(ValueError):
            c.select("aqua:jqlang/jq", "latest", [{"version":"1.7"}, {"version":"1.7.0"}], "1.7")

    def test_age(self):
        for date in [None, "bad", "2026-12-24T07:00:00Z", "2026-12-24T07:00:01Z",
                     "2026-12-23", "2026-12-23T19:00:00"]:
            with self.assertRaises(ValueError):
                c.validate(snapshot(date), TOOLS, NOW)
        for date in ["2026-12-24T09:59:59+03:00", "2026-12-23T18:59:59", "2026-12-22"]:
            self.assertTrue(c.validate(snapshot(date), TOOLS, NOW))
        with self.assertRaisesRegex(ValueError, "Run workflow"):
            c.validate(snapshot("2026-12-24"), TOOLS, NOW)
        self.assertEqual(c.validate(snapshot(None, "26.13.1"), TOOLS, NOW), [])
        with self.assertRaisesRegex(ValueError, "待機期間"):
            c.validate(snapshot(version="26.12.0"), TOOLS, NOW)
        data = snapshot("2026-12-23")
        data["rows"].append(["bun", "1.4.5", "1.5.0", "1.5.0", "2026-12-24"])
        with self.assertRaisesRegex(ValueError, "node, bun.*12-27 21:01 JST.*12:01 UTC"):
            c.validate(data, TOOLS | {"bun": ("1", "1.4.5")}, NOW)

    def test_no_api_for_bad_handoff(self):
        now = datetime.now(c.UTC)
        valid = snapshot("2020-01-01", start=now)
        row, = valid["rows"]
        for bad in [dict(run=["123", "2", "head"]), dict(run=["123", "1", "other"]),
                    dict(started=(now-timedelta(hours=1)).isoformat()),
                    dict(started=(now+timedelta(minutes=5)).isoformat()),
                    dict(rows=[]), dict(rows=[row, row]), dict(rows=[row[:3]+["26.14.0", row[4]]]),
                    dict(rows=[["ruby", *row[1:]]]), snapshot(now.isoformat(), start=now)]:
            os.environ["CANDIDATES"] = json.dumps(valid | bad)
            for mode in ["preview", "publish"]:
                with patch.object(c, "inventory", return_value=TOOLS), patch.object(n, "api") as api, \
                        patch.object(sys, "argv", ["notify", mode]), self.assertRaises(SystemExit):
                    n.main()
                api.assert_not_called()

    def test_command_diagnostic(self):
        def run(args):
            if args[0] == "latest":
                raise c.CollectionError("取得が時間切れ")
            return "[]"

        with self.assertRaisesRegex(c.CollectionError, "mise latest: 取得が時間切れ"):
            c.probe("node", "26", run)

    def test_command_failures(self):
        for line in ["WARN", "ERROR", "403", "429", "partial", "timeout", "DNS", "connection refused"]:
            with self.assertRaises(ValueError):
                c.execute(["/bin/sh", "-c", 'echo "$1" >&2', "sh", line],
                          {}, self.root, time.monotonic()+5)
        with self.assertRaises(ValueError):
            c.execute(["/bin/sh", "-c", "exit 1"], {}, self.root, time.monotonic()+5)
        for raw in ["", "broken", "[]", "{}"]:
            with self.assertRaises(ValueError):
                c.probe("node", "26", lambda cmd: raw)

    def test_timeout_kills_child(self):
        with self.assertRaisesRegex(ValueError, "時間切れ"):
            c.execute(["/bin/sh", "-c", "(sleep 0.6; touch survived) & wait"],
                      {"PATH": "/usr/bin:/bin"}, self.root, time.monotonic()+0.2)
        time.sleep(0.6)
        self.assertFalse((self.root / "survived").exists())
