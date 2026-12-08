"""Exercise the CLI boundary and fail-closed behavior using synthetic xccov data."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
GATE = ROOT / "scripts/ci/coverage_gate.py"


class CoverageGateTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / "build/coverage-gate-tests"
        scratch.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "GameJournal").mkdir()
        self.source = self.root / "GameJournal/App.swift"
        self.source.write_text("// synthetic production source\n")

    def entry(self, covered=70, total=100, path=None):
        return dict(path=str(path or self.source), coveredLines=covered,
                    executableLines=total, lineCoverage=covered / total if total else 0)

    def run_gate(self, entries):
        report = self.root / "coverage.json"
        report.write_text(json.dumps(dict(targets=[dict(files=entries)])))
        return subprocess.run([sys.executable, str(GATE), str(report), "--root", str(self.root),
                               "--summary", str(self.root / "summary.md")],
                              text=True, capture_output=True)

    def test_exactly_seventy_passes(self):
        result = self.run_gate([self.entry()])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS: 70/100", result.stdout)
        self.assertEqual((self.root / "summary.md").read_text(), result.stdout)

    def test_below_threshold_fails_without_rounding(self):
        result = self.run_gate([self.entry(69999, 100000)])
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL: 69999/100000", result.stdout)

    def test_counts_are_weighted_across_all_production_files(self):
        second = self.root / "GameJournal/Screen.swift"
        second.touch()
        result = self.run_gate([self.entry(90, 100), self.entry(0, 10, second)])
        self.assertEqual(result.returncode, 0)
        self.assertIn("PASS: 90/110", result.stdout)

    def test_test_and_generated_files_cannot_inflate_coverage(self):
        result = self.run_gate([self.entry(69), self.entry(999, 999, self.root / "Tests/Test.swift"),
                                self.entry(999, 999, self.root / "DerivedData/Generated.swift")])
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL: 69/100", result.stdout)

    def test_missing_production_file_fails(self):
        (self.root / "GameJournal/Unbuilt.swift").touch()
        result = self.run_gate([self.entry()])
        self.assertEqual(result.returncode, 1)
        self.assertIn("Missing production coverage: Unbuilt.swift", result.stdout)

    def test_invalid_counts_and_duplicates_fail(self):
        for field, value in [("coveredLines", -1), ("coveredLines", 101),
                             ("coveredLines", True), ("executableLines", 0),
                             ("executableLines", "100"), ("lineCoverage", float("nan")),
                             ("lineCoverage", 0.1), ("lineCoverage", None)]:
            with self.subTest(field=field, value=value):
                entry = self.entry()
                entry[field] = value
                result = self.run_gate([entry])
                self.assertEqual(result.returncode, 1)
                self.assertIn("invalid", result.stdout)
        self.assertEqual(self.run_gate([self.entry(), self.entry()]).returncode, 1)

    def test_missing_empty_or_malformed_report_fails(self):
        report = self.root / "missing.json"
        for contents in [None, "", "not JSON", "{}", '{"targets": []}',
                         '{"targets": [null]}', '{"targets": [{"files": [null]}]}']:
            with self.subTest(contents=contents):
                if contents is not None:
                    report.write_text(contents)
                result = subprocess.run([sys.executable, str(GATE), str(report),
                                         "--root", str(self.root)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
                self.assertIn("FAIL:", result.stdout)


if __name__ == "__main__":
    unittest.main()
