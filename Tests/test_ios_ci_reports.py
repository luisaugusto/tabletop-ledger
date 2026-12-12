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
                "uuidgen": "#!/bin/bash\necho fixture-uuid\n",
                "xcrun": """#!/bin/bash
set -eu
case "$1 $2" in
  'simctl list') echo '{"runtimes":[{"isAvailable":true,"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-5","version":"18.5"}]}' ;;
  'simctl create') echo fixture-device ;;
  'simctl shutdown'|'simctl delete') test "$3" = fixture-device ;;
  'xccov view') test -d "$5"; echo '{"targets":[]}' ;;
  *) exit 2 ;;
esac
""",
                "xcodebuild": """#!/bin/bash
set -eu
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -resultBundlePath ]]; then
    mkdir "$2"
    exit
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
            for attempt in (1, 2):
                report = root / f"attempt {attempt}"
                result = subprocess.run(command, env={**env, "IOS_TEST_REPORT_DIR": str(report)},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((report / "TestResults.xcresult").is_dir())
                self.assertEqual((report / "coverage.json").read_text(), '{"targets":[]}\n')
            self.assertEqual(marker.read_text(), "old result")
            self.assertEqual(old_coverage.read_text(), "old coverage")
