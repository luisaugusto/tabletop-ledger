"""Exercise the CLI boundary and fail-closed behavior using synthetic xccov data."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
GATE = ROOT / "scripts/ci/coverage_gate.py"

spec = importlib.util.spec_from_file_location("coverage_gate", GATE)
coverage_gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage_gate)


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


    def test_archive_accepts_only_valid_physical_source_lines(self):
        self.assertEqual(
            coverage_gate.archive_lines("1: *\n2: 15 [\n(65, 0, 11)\n]\n3: 0\n", self.source, 3),
            {2: True, 3: False},
        )
        for bad in ["1: *", "1: 0\n1: 1", "4: 1", "1: negative"]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                coverage_gate.archive_lines(bad, self.source, 3)

    def test_combined_counts_unique_lines_and_preserves_ios_only_code(self):
        root = self.source.parent
        models, store = root / "Models.swift", root / "Store.swift"
        for path in (self.source, models, store):
            path.write_text("one\ntwo\nthree\n")
        first, second = self.root / "model.lcov", self.root / "store.lcov"
        first.write_text(
            f"SF:{models}\nDA:1,2\nDA:2,7\nDA:3,0\nend_of_record\n"
            f"SF:{self.source}\nDA:3,900\nend_of_record\n"
        )
        second.write_text(
            f"SF:{models}\nDA:1,0\nDA:2,8\nend_of_record\n"
            f"SF:{store}\nDA:2,9\nend_of_record\n"
        )
        archived = {
            self.source: "1: 2\n2: *\n3: 0\n",
            models: "1: 0\n2: 1\n3: *\n",
            store: "1: 1\n2: 0\n3: *\n",
        }
        files = {path: (1, 2) for path in archived}
        with patch.object(coverage_gate, "archive_paths", return_value={f: f for f in files}):
            with patch.object(coverage_gate, "read_archive", side_effect=lambda bundle, source: archived[source]):
                counts, ios_hit, ios_total, added_hits = coverage_gate.combined_lines(files, [first, second], None)
        self.assertEqual(counts, {self.source: (1, 2), models: (2, 3), store: (2, 2)})
        self.assertEqual((ios_hit, ios_total, added_hits), (3, 6, 2))

    def test_archive_lookup_preserves_recorded_alias(self):
        alias = self.root / "Alias"
        alias.symlink_to(self.source.parent, target_is_directory=True)
        recorded = alias / self.source.name
        sources = {self.source.resolve(): (1, 2)}
        with patch.object(coverage_gate.subprocess, "run", return_value=Mock(stdout=f"{recorded}\n")):
            self.assertEqual(coverage_gate.archive_paths(None, sources), {self.source.resolve(): recorded})
        with patch.object(coverage_gate.subprocess, "run", return_value=Mock(stdout="")):
            with self.assertRaisesRegex(ValueError, "Missing iOS archived source"):
                coverage_gate.archive_paths(None, sources)
        with patch.object(coverage_gate.subprocess, "run",
                          return_value=Mock(stdout=f"{recorded}\n{self.source}\n")):
            with self.assertRaisesRegex(ValueError, "Duplicate path"):
                coverage_gate.archive_paths(None, sources)

    def test_missing_or_invalid_native_coverage_fails_closed(self):
        root = self.source.parent
        models, store = root / "Models.swift", root / "Store.swift"
        sources = {models: 3, store: 3}
        report = self.root / "fast.lcov"
        valid_store = f"SF:{store}\nDA:1,1\nend_of_record\n"
        for contents in [
            "", f"SF:{models}\nDA:1,1", f"SF:{models}\nDA:1,1\nend_of_record\n",
            f"SF:{models}\nDA:4,1\nend_of_record\n" + valid_store,
            f"SF:{models}\nDA:1,1\nDA:1,1\nend_of_record\n" + valid_store,
            f"SF:{models}\nDA:1,0\nend_of_record\n" + valid_store,
        ]:
            report.write_text(contents)
            with self.subTest(contents=contents), self.assertRaises(ValueError):
                coverage_gate.native_lines([report], sources)


if __name__ == "__main__":
    unittest.main()
