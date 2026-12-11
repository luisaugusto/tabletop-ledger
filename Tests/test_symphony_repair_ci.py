import json
from pathlib import Path
import runpy
import unittest

ci = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools/symphony/pr_repair_ci.py"))
sha = "a" * 40
log = (b"2026-01-01T00:00:00Z /Users/private/mac/Tests/iOS/SomeUITests.swift:205: error: "
       b"-[GameJournalUITests.SomeUITests testSingleScore] : "
       b"Failed to get matching snapshots: private value TOKEN\n")

class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.run_info = dict(id=122, run_attempt=2, head_sha=sha, event="pull_request",
                             path=ci["WORKFLOW"], status="completed", conclusion="failure",
                             pull_requests=[{"number": 38}], head_repository={"full_name": ci["REPO"]})
        self.job = dict(id=339, run_id=122, head_sha=sha, name=ci["JOB"],
                        status="completed", conclusion="failure")
        self.reads = []

    def api(self, url, limit, token):
        self.assertTrue(url.startswith(ci["API"]))
        self.reads.append(url)
        if "workflows" in url:
            return json.dumps({"workflow_runs": [self.run_info]}).encode()
        self.assertIn("/attempts/2/jobs", url)
        return json.dumps({"jobs": [self.job]}).encode()

    def fetch(self, path, token):
        self.assertEqual(path, "actions/jobs/339/logs")
        self.reads.append(path)
        return log

    def test_exact_head_and_redacted_source(self):
        [entry] = ci["collect"](38, sha, "secret", self.api, self.fetch)
        self.assertEqual(entry["failures"], [{"source": "Tests/iOS/SomeUITests.swift", "line": 205,
                                              "test": "SomeUITests.testSingleScore",
                                              "category": "Failed to get matching snapshots"}])
        self.assertTrue(entry["job"].endswith("/runs/122/job/339"))
        self.assertNotIn("private", str(entry))
        self.assertNotIn("TOKEN", str(entry))

    def test_never_fetch_logs_for_wrong_head_pr_or_workflow(self):
        scenarios = [
            (self.run_info, "head_sha", "b" * 40),
            (self.run_info, "pull_requests", [{"number": 39}]),
            (self.run_info, "path", ".github/workflows/unknown.yml"),
            (self.run_info, "conclusion", "success"),
            (self.job, "head_sha", "b" * 40),
        ]
        for obj, key, value in scenarios:
            with self.subTest(key=key):
                old = obj[key]
                obj[key] = value
                self.assertEqual(ci["collect"](38, sha, "secret", self.api, self.fetch), [])
                obj[key] = old
        self.assertFalse(any(path.startswith("actions/jobs") for path in self.reads))

    def test_unavailable_logs_keep_only_verified_job_link(self):
        def unavailable(*_):
            raise OSError("secret URL")
        [entry] = ci["collect"](38, sha, "secret", self.api, unavailable)
        self.assertEqual(entry["failures"], [])
        self.assertNotIn("secret", str(entry))

    def test_rejects_non_repo_source(self):
        self.assertEqual(ci["summarize"](log.replace(b"Tests/iOS/", b"scripts/")), [])
