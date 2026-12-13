import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class IOSCIReportTests(unittest.TestCase):
    def test_attempts_write_separate_reports_without_touching_old_bundle(self):
        with tempfile.TemporaryDirectory(prefix="ledger ci ") as temp:
            root = Path(temp)
            script = root / "scripts/ci/ios-tests.sh"
            script.parent.mkdir(parents=True)
            shutil.copyfile(ROOT / "scripts/ci/ios-tests.sh", script)
            old = root / "build/ci/TestResults.xcresult"
            old.mkdir(parents=True)
            marker = old / "keep"
            marker.write_text("old result")
            old_coverage = old.parent / "coverage.json"
            old_coverage.write_text("old coverage")
            bin_dir = root / "bin"
            bin_dir.mkdir()
            stubs = {
                "uname": '#!/bin/bash\ntest "$1" = -m && echo "${FIXTURE_ARCH:-arm64}"\n',
                "uuidgen": "#!/bin/bash\necho fixture-uuid\n",
                "xcrun": """#!/bin/bash
set -eu
case "$1 $2" in
  'simctl list') echo '{"runtimes":[{"isAvailable":true,"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-5","version":"18.5"}]}' ;;
  'simctl create') echo fixture-device ;;
  'simctl shutdown') test "$3" = fixture-device ;;
  'simctl delete') test "$3" = fixture-device; echo 'deleted fixture device' ;;
  'xccov view') test -d "$5"; echo '{"targets":[]}' ;;
  *) exit 2 ;;
esac
""",
                "xcodebuild": """#!/bin/bash
set -eu
args=" $* "
[[ "$args" == *" ARCHS=${FIXTURE_ARCH:-arm64} "* && "$args" == *" ONLY_ACTIVE_ARCH=YES "* ]]
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -resultBundlePath ]]; then
    mkdir "$2"
    exit "${FIXTURE_XCODEBUILD_STATUS:-0}"
  fi
  shift
done
exit 2
""",
            }
            for name, content in stubs.items():
                stub = bin_dir / name
                stub.write_text(content)
                stub.chmod(0o755)
            env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
                   "GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "self-hosted"}
            env.pop("IOS_TEST_REPORT_DIR", None)
            command = ["bash", str(script), "--self-hosted-ci"]
            first = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(first.returncode, 1)
            self.assertIn("Remove or move", first.stderr)
            for attempt, arch in enumerate(("arm64", "x86_64"), start=1):
                report = root / f"attempt {attempt}"
                result = subprocess.run(command, env={**env, "IOS_TEST_REPORT_DIR": str(report), "FIXTURE_ARCH": arch},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((report / "TestResults.xcresult").is_dir())
                self.assertEqual((report / "coverage.json").read_text(), '{"targets":[]}\n')
                timings = (report / "ios-timings.tsv").read_text().splitlines()
                self.assertEqual([line.split("\t")[0] for line in timings],
                                 ["simulator-setup", "xcodebuild", "coverage-export"])
                self.assertTrue(all(line.endswith("\t0") for line in timings))
            failed_report = root / "failed attempt"
            failure = subprocess.run(command, env={**env, "IOS_TEST_REPORT_DIR": str(failed_report),
                                                   "FIXTURE_XCODEBUILD_STATUS": "65"},
                                     capture_output=True, text=True)
            self.assertEqual(failure.returncode, 65, failure.stderr)
            self.assertIn("deleted fixture device", failure.stdout)
            self.assertTrue((failed_report / "TestResults.xcresult").is_dir())
            self.assertFalse((failed_report / "coverage.json").exists())
            timings = (failed_report / "ios-timings.tsv").read_text().splitlines()
            self.assertEqual([line.split("\t")[0] for line in timings], ["simulator-setup", "xcodebuild"])
            self.assertTrue(timings[-1].endswith("\t65"))
            self.assertEqual(marker.read_text(), "old result")
            self.assertEqual(old_coverage.read_text(), "old coverage")
