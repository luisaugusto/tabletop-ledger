import fcntl
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from threading import Event, Thread
import unittest
from unittest import mock


helpers = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools/symphony/local-simulator-test"))


class RepairSimulatorTests(unittest.TestCase):
    def test_guarded_repair_compiles_without_a_simulator_or_coverage(self):
        main = helpers["main"]
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory).resolve()
            scratch = home / "workspaces" / ".pr-repair-0123456789abcdef"
            scratch.mkdir(parents=True)
            objects = b'{"objects":{"project":{"isa":"PBXProject"}}}'
            build = mock.Mock(return_value=0)
            with mock.patch.dict(main.__globals__, HOME=home, run_repair_xcode=build), \
                 mock.patch.object(Path, "cwd", return_value=scratch), \
                 mock.patch.object(sys, "argv", ["local-simulator-test", "--repair"]), \
                 mock.patch.object(subprocess, "check_output", return_value=objects) as project:
                main()
                project.assert_called_once()
                self.assertEqual(project.call_args.args[0][0], "/usr/bin/plutil")
                command = build.call_args.args[0]
                self.assertEqual(command[-1], "build-for-testing")
                self.assertIn("generic/platform=iOS Simulator", command)
                self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
                self.assertNotIn("-enableCodeCoverage", command)
                self.assertNotIn("-resultBundlePath", command)
            self.assertEqual(list(scratch.iterdir()), [])

    def test_failed_repair_compile_saves_log_without_test_results(self):
        compile_repair = helpers["compile_repair"]
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)

            def failed(_command, log):
                log.write_text("compiler diagnostic")
                return 1

            with mock.patch.dict(compile_repair.__globals__, HOME=home, run_repair_xcode=failed):
                code, message = compile_repair(home)
            self.assertEqual(code, 7)
            self.assertIn("could not compile", message)
            [report] = (home / "repair-test-failures").iterdir()
            self.assertEqual((report / "xcodebuild.log").read_text(), "compiler diagnostic")
            self.assertFalse((report / "TestResults.xcresult").exists())

    def test_public_compile_location_never_copies_raw_diagnostics(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log = root / "xcodebuild.log"
            log.write_text(
                "/private/another/Tests/Hidden.swift:4:2: error: secret\n"
                f"{root}/Tests/../Hidden.swift:4:2: error: secret\n"
                f"{root}/Tests/iOS/ApplicationTests.swift:323:33: error: "
                "setter is inaccessible; raw secret text\n"
            )
            self.assertEqual(
                helpers["repair_error_location"](root, log),
                "TABLETOP_REPAIR_DIAGNOSTIC Tests/iOS/ApplicationTests.swift:323 inaccessible-setter",
            )
            log.write_text("/private/Tests/Hidden.swift:4:2: error: secret\n")
            self.assertIsNone(helpers["repair_error_location"](root, log))

    def test_repair_waits_for_slot_but_manual_mode_does_not(self):
        with tempfile.TemporaryDirectory() as directory:
            lock_path = Path(directory) / "lock"
            waiting, acquired = Event(), Event()

            def repair():
                with lock_path.open("a") as handle:
                    waiting.set()
                    if helpers["lock_simulator"](handle, wait=True):
                        acquired.set()

            with lock_path.open("a") as first:
                self.assertTrue(helpers["lock_simulator"](first, wait=True))
                with lock_path.open("a") as manual:
                    self.assertFalse(helpers["lock_simulator"](manual, wait=False))
                worker = Thread(target=repair, daemon=True)
                worker.start()
                self.assertTrue(waiting.wait(1))
                self.assertFalse(acquired.wait(0.05))
                fcntl.flock(first, fcntl.LOCK_UN)
            worker.join(2)
            self.assertTrue(acquired.is_set())

    def test_retains_bounded_private_failure_diagnostics(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            log = home / "raw.log"
            result = home / "results.xcresult"
            log.write_bytes(b"X" * helpers["MAX_LOG_BYTES"] + b"last line\n")
            result.mkdir()
            (result / "Info.plist").write_text("fixture")
            for n in range(helpers["MAX_FAILURES"] + 2):
                helpers["retain_failure"](home, log, result, f"failure {n}")
            reports = home / "repair-test-failures"
            self.assertEqual(reports.stat().st_mode & 0o777, 0o700)
            self.assertEqual(len(list(reports.iterdir())), helpers["MAX_FAILURES"])
            for report in reports.iterdir():
                self.assertEqual(report.stat().st_mode & 0o777, 0o700)
                saved = (report / "xcodebuild.log").read_bytes()
                self.assertTrue(saved.endswith(b"last line\n"))
                self.assertEqual(len(saved), helpers["MAX_LOG_BYTES"])
                self.assertEqual((report / "TestResults.xcresult/Info.plist").read_text(), "fixture")

    def test_rejects_result_symlink_large_file_and_hardlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            result = root / "results.xcresult"
            result.mkdir()
            external = root / "external"
            external.write_text("not part of the bundle")
            (result / "bad").symlink_to(external)
            self.assertFalse(helpers["result_fits"](result))
            (result / "bad").unlink()
            os.link(external, result / "bad")
            self.assertFalse(helpers["result_fits"](result))
            (result / "bad").unlink()
            with (result / "large").open("wb") as bundle:
                bundle.truncate(helpers["MAX_RESULT_BYTES"] + 1)
            self.assertFalse(helpers["result_fits"](result))

    def test_timeout_kills_xcode_process_group_and_keeps_log(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "xcodebuild.log"
            run = helpers["run_repair_xcode"]
            with mock.patch.dict(run.__globals__, REPAIR_TIMEOUT=0.25):
                with self.assertRaises(subprocess.TimeoutExpired):
                    run([sys.executable, "-u", "-c", "import time; print('started'); time.sleep(15)"], log)
            self.assertEqual(log.read_text(), "started\n")


if __name__ == "__main__":
    unittest.main()
