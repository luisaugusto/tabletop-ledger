import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("ios_ci_timing", ROOT / "scripts/ci/ios_ci_timing.py")
timing = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(timing)


class IOSTimingTests(unittest.TestCase):
    def test_completed_job_uses_job_timestamps_for_queue_elapsed_and_upload(self):
        job = {
            "run_attempt": 2,
            "created_at": "2026-01-01T10:00:00Z",
            "started_at": "2026-01-01T10:01:05Z",
            "completed_at": "2026-01-01T10:17:34Z",
            "steps": [{"name": "Preserve test and coverage reports",
                       "started_at": "2026-01-01T10:17:03Z", "completed_at": "2026-01-01T10:17:30Z"}],
        }
        summary = timing.completed_job_summary(job)
        self.assertIn("| Queue delay (created to started) | 1m 05s |", summary)
        self.assertIn("| Job elapsed (started to completed) | 16m 29s |", summary)
        self.assertIn("| Report artifact upload (Actions step) | 27s |", summary)
        del job["created_at"]
        job["steps"] = []
        incomplete = timing.completed_job_summary(job)
        self.assertIn("| Queue delay (created to started) | Unavailable |", incomplete)
        self.assertIn("| Job elapsed (started to completed) | 16m 29s |", incomplete)
        self.assertIn("| Report artifact upload (Actions step) | Unavailable |", incomplete)

    def test_runner_summary_uses_xcresult_count_durations_and_failures(self):
        def node(kind, name, children=(), **attributes):
            return {"nodeType": kind, "name": name, "children": list(children), **attributes}

        slow = node("Test Case", "testSlow()", [node("Test Case Run", "Attempt 1")],
                    result="Passed", durationInSeconds=71.5, nodeIdentifier="EditorTests/testSlow()")
        failure = node("Test Case", "testFailure()", result="Failed", durationInSeconds=5,
                       nodeIdentifier="EditorTests/testFailure()")
        ui_suite = node("Test Suite", "EditorTests", [failure, slow])
        results = {"devices": [{"osBuildNumber": "fixture-build"}], "testNodes": [node("Test Plan", "Ledger", [
            node("Unit test bundle", "GameJournalTests", [node("Test Case", "testRender()", result="Passed")],
                 durationInSeconds=14),
            node("UI test bundle", "GameJournalUITests", [ui_suite], durationInSeconds=80),
        ])]}
        build = {"startTime": 1020, "endTime": 1040, "status": "succeeded"}
        env = {
            "IOS_CI_STARTED_AT": "1000", "GITHUB_RUN_ATTEMPT": "3", "RUNNER_ENVIRONMENT": "self-hosted",
            "FOUNDATION_SECONDS": "8", "FOUNDATION_OUTCOME": "success", "IOS_TESTS_SECONDS": "106",
            "IOS_TESTS_OUTCOME": "failure", "COVERAGE_OUTCOME": "failure", "COVERAGE_SECONDS": "1",
            "UPLOAD_OUTCOME": "success", "UPLOAD_STARTED_AT": "1130", "CI_JOB_STATUS": "failure",
        }
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            bundle = directory / "TestResults.xcresult"
            bundle.mkdir()
            (directory / "ios-timings.tsv").write_text("simulator-setup\t3\t0\nxcodebuild\t100\t65\n")
            (directory / "xcode-version.txt").write_text("Xcode 27.2\nBuild version fixture\n")
            (directory / "runtime.txt").write_text("com.apple.CoreSimulator.SimRuntime.iOS-27-2\n")
            with patch.object(timing.subprocess, "run", side_effect=[
                    subprocess.CompletedProcess([], 0, stdout=json.dumps(build)),
                    subprocess.CompletedProcess([], 0, stdout=json.dumps(results)),
            ]) as run:
                summary = timing.runner_summary(directory, env, 1135)
            self.assertEqual([call.args[0] for call in run.call_args_list], [
                ["xcrun", "xcresulttool", "get", "build-results", "--path", str(bundle)],
                ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle)],
            ])
        self.assertIn("Xcode 27.2 Build version fixture", summary)
        self.assertIn("iOS-27-2 (fixture-build)", summary)
        self.assertIn("| Runner steps elapsed | 2m 15s | failure |", summary)
        self.assertIn("| Foundation Swift and LCOV (2 executables) | 8s | success |", summary)
        self.assertIn("| Simulator runtime selection and device creation | 3s | success |", summary)
        self.assertIn("| `xcodebuild test` total | 1m 40s | exit 65 |", summary)
        self.assertIn("| Xcode build action | 20s | <code>succeeded</code> |", summary)
        self.assertIn("| App-hosted <code>GameJournalTests</code> | 1 | 0 | 0 | 14s |", summary)
        self.assertIn("| UI suite <code>EditorTests</code> | 2 | 1 | 0 | 1m 16s (cases) |", summary)
        self.assertIn("| UI total <code>GameJournalUITests</code> | 2 | 1 | 0 | 1m 20s |", summary)
        self.assertIn("| Combined coverage gate | 1s | failure |", summary)
        self.assertIn("| Report artifact upload window | 5s | success |", summary)
        slow_label = "<code>EditorTests/testSlow()</code> · 1m 12s"
        failure_label = "<code>EditorTests/testFailure()</code> · 5s"
        self.assertLess(summary.index(slow_label), summary.index(failure_label))
        self.assertIn("**Failed cases (1)** <code>EditorTests/testFailure()</code>", summary)

    def test_early_failure_summary_keeps_known_step_outcomes(self):
        summary = timing.runner_summary(None, {
            "CI_JOB_STATUS": "failure", "CI_REGRESSIONS_OUTCOME": "failure",
            "IOS_TESTS_OUTCOME": "skipped", "UPLOAD_OUTCOME": "skipped", "UPLOAD_STARTED_AT": "1120",
        }, 1130)
        self.assertIn("**Python CI regressions failed.**", summary)
        self.assertIn("| Runner steps elapsed | Unavailable | failure |", summary)
        self.assertIn("| iOS test step | Unavailable | skipped |", summary)
        self.assertIn("| Report artifact upload window | Unavailable | skipped |", summary)
        self.assertIn("XCTest case timings unavailable", summary)
