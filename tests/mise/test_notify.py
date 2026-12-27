import copy
import json
import unittest
from unittest.mock import patch

from scripts import mise_notify as n

A = ("aqua:cli/cli", "1", "2")
B = ("java", "temurin-21.0.1+1", "temurin-21.0.2+2")
C = ("node", "26.0", "26.1")


class Notification(unittest.TestCase):
    def setUp(self):
        self.issues = []
        self.comments = []
        self.writes = []
        self.fail_method = None
        self.head = "base"
        self.run_id = 0
        self.drop_assignment = False
        self.enterContext(patch.object(n, "api", self.api))

    def api(self, path, method="GET", **payload):
        path = path.split("?")[0]
        if method != "GET":
            self.writes.append((method, path))
            if method == self.fail_method:
                raise RuntimeError("API error")
        if path == "commits/main":
            return {"sha": self.head}
        if path == "issues":
            if method == "GET":
                return copy.deepcopy(self.issues)
            data = dict(number=len(self.issues)+1, state="open", html_url="url",
                        user={"login": n.BOT}, updated_at="now", **payload)
            data["assignees"] = [] if self.drop_assignment else [
                {"login": name} for name in payload["assignees"]]
            self.issues.append(data)
            return data.copy()
        if path.startswith("issues/comments/"):
            return self.comments[int(path.split("/")[-1])-1]
        issue = self.issues[int(path.split("/")[1])-1]
        if path.endswith("/comments"):
            if method == "GET":
                return self.comments
            comment = dict(id=len(self.comments)+1, user={"login": n.BOT}, **payload)
            self.comments.append(comment)
            return comment
        if path.endswith("/assignees"):
            issue["assignees"] = [{"login": name} for name in payload["assignees"]]
        elif method == "PATCH":
            issue.update(payload)
        return copy.deepcopy(issue)

    def notify(self, rows, publish=True):
        self.run_id += 1
        return n.notify(n.normalize(rows), "base", str(self.run_id), publish)

    def test_preview_and_empty(self):
        self.notify([])
        self.assertIn("$tool-update", self.notify([A], False))
        self.assertEqual(self.writes, [])
        self.notify([A])
        self.notify([B], False)
        self.assertEqual(self.writes, [("POST", "issues")])

    def test_open_issue(self):
        self.notify([B, A])
        self.notify([A, B])
        self.assertEqual(len(self.writes), 1)
        issue = self.issues[0]
        for rows in [[A, B, C], [B, C], [C], []]:
            self.notify(rows)
            self.assertEqual(n.split_body(issue["body"]), ("", rows, ""))
        self.notify([])
        self.assertEqual(len(self.comments), 4)
        self.assertEqual(issue["state"], "open")
        self.assertIn("ありません", issue["title"])

    def test_manual_notes(self):
        self.notify([A])
        issue = self.issues[0]
        issue["body"] += "\nメモ"
        for publish in [False, True]:
            with self.assertRaisesRegex(ValueError, "コメント"):
                self.notify([B], publish)
        self.assertEqual(len(self.writes), 1)

    def test_concurrent_edit(self):
        self.notify([A])
        def edit(path, method="GET", **payload):
            if path == "commits/main" and self.comments:
                self.issues[0]["body"] += "\nメモ"
            return self.api(path, method, **payload)
        with patch.object(n, "api", edit), self.assertRaises(ValueError):
            self.notify([B])
        self.assertTrue(self.issues[0]["body"].endswith("メモ"))

    def test_changed_retry(self):
        self.notify([A])
        self.fail_method = "PATCH"
        with self.assertRaises(RuntimeError):
            self.notify([B])
        self.fail_method = None
        self.assertIn("訂正", self.notify([A], False))
        self.assertEqual(len(self.comments), 1)
        self.notify([A])
        self.assertIn("訂正", self.comments[-1]["body"])
        self.notify([B])
        self.assertEqual(len(self.comments), 3)
        self.assertEqual(n.split_body(self.issues[0]["body"])[1], [B])

    def test_correction_retry(self):
        self.notify([A])
        self.fail_method = "PATCH"
        for candidate in [B, C, C]:
            with self.assertRaises(RuntimeError):
                self.notify([candidate])
        self.fail_method = None
        self.notify([C])
        self.assertEqual(len(self.comments), 2)
        self.assertIn(n.changes([B], [C]), self.comments[-1]["body"])
        self.assertEqual(n.split_body(self.issues[0]["body"])[1], [C])

    def test_stale_preview(self):
        self.head = "other"
        with self.assertRaisesRegex(ValueError, "Run workflow"):
            self.notify([A], False)

    def test_closed_issue(self):
        self.notify([A, B, C])
        self.issues[0]["state"] = "closed"
        for rows in [[A, B, C], [B, C], []]:
            self.notify(rows)
        self.assertEqual(len(self.writes), 1)
        self.notify([("node", "26.0", "26.2")])
        self.assertEqual(len(self.issues), 2)
        self.issues[1]["state"] = "closed"
        self.notify([("node", "26.0", "26.2")])
        self.assertEqual(len(self.issues), 2)

    def close_after_failed_patch(self):
        self.notify([A])
        self.fail_method = "PATCH"
        with self.assertRaises(RuntimeError):
            self.notify([B])
        self.fail_method = None
        self.issues[0]["state"] = "closed"
        self.writes.clear()

    def test_closed_pending_same_candidates(self):
        self.close_after_failed_patch()
        preview = self.notify([B], False)
        self.notify([B])
        self.assertEqual(self.writes, [])
        self.assertNotIn("新規作成", preview)

    def test_closed_pending_reverted_candidates(self):
        self.close_after_failed_patch()
        preview = self.notify([A], False)
        self.assertFalse(self.writes)
        self.notify([A])
        self.assertEqual(self.writes, [("POST", "issues")])
        self.assertIn("新規作成", preview)
        self.assertEqual(self.issues[0]["state"], "closed")
        self.assertEqual(n.split_body(self.issues[1]["body"])[1], [A])

    def test_assignment_retry(self):
        self.drop_assignment = True
        with self.assertRaises(ValueError):
            self.notify([A])
        self.notify([A])
        self.assertEqual(self.writes, [("POST", "issues"), ("POST", "issues/1/assignees")])

    def test_patch_retry(self):
        self.notify([A])
        self.fail_method = "PATCH"
        with self.assertRaises(RuntimeError):
            self.notify([B])
        self.fail_method = None
        self.notify([B])
        self.assertEqual(len(self.comments), 1)
        self.assertEqual(n.split_body(self.issues[0]["body"])[1], [B])
        self.notify([A])
        self.notify([B])
        self.assertEqual(len(self.comments), 3)

    def test_unrelated_and_ambiguous(self):
        self.issues.extend([{"pull_request": {}}, {"user": {"login": "human"}, "body": n.START},
                            {"user": {"login": n.BOT}, "title": "other", "body": ""}])
        self.notify([A])
        self.assertEqual(len(self.issues), 4)
        self.issues.append(copy.deepcopy(self.issues[-1]))
        with self.assertRaises(ValueError):
            self.notify([B])
        self.issues.pop()
        self.issues[-1]["body"] = n.START
        with self.assertRaises(ValueError):
            self.notify([B])
        self.assertEqual(len(self.writes), 1)

    def test_stale_commit(self):
        self.head = "other"
        with self.assertRaises(ValueError):
            self.notify([A])
        self.assertFalse(self.writes)

    def test_creation_readback_failure(self):
        def dropped(path, method="GET", **payload):
            if path == "issues/1":
                raise RuntimeError("connection lost")
            return self.api(path, method, **payload)

        with patch.object(n, "api", dropped), self.assertRaises(RuntimeError):
            self.notify([A])
        self.notify([A])
        self.assertEqual(self.writes, [("POST", "issues")])

    def test_closed_new_tool(self):
        self.notify([A])
        self.issues[0]["state"] = "closed"
        self.issues[0]["body"] += "\n前回のメモ"
        self.notify([A, B])
        self.assertEqual(len(self.issues), 2)
        self.assertNotIn("前回のメモ", self.issues[1]["body"])

    def test_bad_state(self):
        self.notify([A])
        issue = self.issues[0]
        issue["body"] = issue["body"].replace("candidates:", "candidates:corrupt")
        with self.assertRaises(ValueError):
            self.notify([B])
        self.assertEqual(len(self.writes), 1)
