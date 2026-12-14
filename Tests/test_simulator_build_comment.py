"""The write-capable workflow consumes only trusted, matching API metadata."""

import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "ci"))
import simulator_build_comment as publisher


class SimulatorBuildCommentTest(unittest.TestCase):
    def setUp(self):
        self.repo = "owner/ledger"
        self.sha = "a" * 40
        self.event = {"action": "completed", "workflow_run": {"id": 100, "run_attempt": 2}}
        self.run = {
            "id": 100, "run_attempt": 2, "event": "pull_request", "status": "completed",
            # Tests may fail after a genuinely successful simulator upload.
            "conclusion": "failure", "path": ".github/workflows/pr-tests.yml",
            "repository": {"id": 1}, "head_repository": {"id": 2},
            "head_sha": self.sha, "head_branch": "topic", "pull_requests": [],
        }
        self.pr = {
            "state": "open", "base": {"repo": {"id": 1}},
            "head": {"sha": self.sha, "ref": "topic", "repo": {"id": 2}},
        }
        self.jobs = [{
            "name": "Build and package the unsigned iOS Simulator app", "conclusion": "success",
            "steps": [{"name": "Publish simulator-only artifact", "conclusion": "success"}],
        }]
        self.artifacts = [{"name": f"simulator-pr-8-{self.sha}", "expired": False, "id": 101}]
        self.comments = []
        self.writes = []

    def publish(self, second_pr=None):
        prs = iter([self.pr, self.pr if second_pr is None else second_pr])

        def request(path, *args):
            if args:
                self.writes.append((path, args))
            elif path.endswith("/actions/runs/100"):
                return self.run
            elif path.endswith("/pulls/8"):
                return next(prs)
            else:
                self.fail(f"Unexpected API path: {path}")

        def lists(path, key=None):
            return {"jobs": self.jobs, "artifacts": self.artifacts, None: self.comments}[key]

        with patch.object(publisher, "api", side_effect=request), patch.object(publisher, "list_items", side_effect=lists):
            return publisher.publish(self.repo, 1, self.event)

    def test_posts_direct_artifact_on_verified_open_pr_even_if_tests_failed(self):
        self.assertIn("PR #8", self.publish())
        [(path, args)] = self.writes
        self.assertEqual(path, "repos/owner/ledger/issues/8/comments")
        self.assertEqual(args[:2], ("--method", "POST"))
        self.assertIn("/actions/runs/100/artifacts/101", args[-1])
        self.assertIn(self.sha, args[-1])
        self.assertIn("cannot be installed on an iPhone", args[-1])

    def test_updates_only_the_existing_workflow_bot_comment(self):
        self.comments = [
            {"id": 10, "user": {"login": "luisaugusto"}, "body": publisher.MARKER + "\n"},
            {"id": 11, "user": {"login": "github-actions[bot]"},
             "body": publisher.comment_content(self.repo, 99, 1, 90, self.sha)},
        ]
        self.publish()
        self.assertEqual(self.writes[0][0], "repos/owner/ledger/issues/comments/11")
        self.assertEqual(self.writes[0][1][:2], ("--method", "PATCH"))

    def test_stale_run_attempt_does_not_replace_current_comment(self):
        self.comments = [{"id": 11, "user": {"login": "github-actions[bot]"},
                          "body": publisher.comment_content(self.repo, 100, 3, 110, self.sha)}]
        self.assertIn("newer build", self.publish())
        self.assertEqual(self.writes, [])

    def test_stale_pr_head_is_rechecked_at_write_boundary(self):
        changed = {**self.pr, "head": {**self.pr["head"], "sha": "b" * 40}}
        self.assertIn("changed before", self.publish(second_pr=changed))
        self.assertEqual(self.writes, [])

    def test_wrong_workflow_or_superseded_run_attempt_cannot_write(self):
        run = self.run
        for override in ({"path": ".github/workflows/other.yml"}, {"run_attempt": 3}):
            with self.subTest(override=override):
                self.run = {**run, **override}
                self.assertIn("Not the current", self.publish())
                self.assertEqual(self.writes, [])

    def test_ambiguous_expired_or_foreign_artifact_cannot_write(self):
        good, = self.artifacts
        for artifacts in ([good, {**good, "id": 102}], [{**good, "expired": True}],
                          [{**good, "name": f"simulator-pr-8-{'b' * 40}"}]):
            with self.subTest(artifacts=artifacts):
                self.artifacts = artifacts
                self.assertIn("No unique", self.publish())
                self.assertEqual(self.writes, [])

    def test_associated_pr_mismatch_cannot_write(self):
        self.run["pull_requests"] = [{"number": 9}]
        self.assertIn("associated PR", self.publish())
        self.assertEqual(self.writes, [])

    def test_no_successful_simulator_upload_cannot_write(self):
        self.jobs[0]["steps"][0]["conclusion"] = "failure"
        self.assertIn("No successful", self.publish())
        self.assertEqual(self.writes, [])
