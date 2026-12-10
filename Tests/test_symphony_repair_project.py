import runpy
import unittest
from pathlib import Path


allowed = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools/symphony/local-simulator-test"))[
    "repair_project_allowed"
]


class RepairProjectTests(unittest.TestCase):
    def test_accepts_default_roots_and_an_ordinary_build_file(self):
        self.assertTrue(allowed({
            "project": {"isa": "PBXProject", "projectDirPath": "", "projectRoot": ""},
            "file": {"isa": "PBXBuildFile", "fileRef": "swift-source"},
        }))

    def test_refuses_alternate_project_roots(self):
        for key in ("projectDirPath", "projectRoot"):
            for value in ("/tmp/other-checkout", "../other-checkout", "different-directory"):
                with self.subTest(key=key, value=value):
                    self.assertFalse(allowed({"project": {"isa": "PBXProject", key: value}}))

    def test_refuses_per_file_settings(self):
        for value in ({"COMPILER_FLAGS": "-DOVERRIDE"}, {"ATTRIBUTES": ["Custom"]}, "invalid"):
            with self.subTest(value=value):
                self.assertFalse(allowed({"file": {"isa": "PBXBuildFile", "settings": value}}))


if __name__ == "__main__":
    unittest.main()
