import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "foundation_sources", Path(__file__).resolve().parents[1] / "scripts/ci/foundation_sources.py")
sources = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sources)


class FoundationManifestTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.suites = {name: sorted(paths) for name, paths in sources.REQUIRED.items()}
        for name in set().union(*sources.REQUIRED.values()):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        self.manifest = self.root / sources.MANIFEST

    def write_manifest(self):
        self.manifest.write_text(json.dumps(self.suites))

    def test_accepts_a_separate_test_or_app_source(self):
        for path in ["GameJournal/Catalog.swift", "Tests/CatalogTests.swift"]:
            (self.root / path).touch()
            self.suites["model-tests"].append(path)
        self.write_manifest()
        self.assertEqual(sources.read_suites(self.root), self.suites)

    def test_rejects_flags_traversal_shell_syntax_and_missing_sources(self):
        for path in ["-Xfrontend", "@flags.txt", "Tests/../outside.swift",
                     "Tests/$(touch-HOST).swift", "Tests/Absent.swift", "Tests/iOS/Platform.swift"]:
            with self.subTest(path=path):
                self.suites["model-tests"].append(path)
                self.write_manifest()
                with self.assertRaises(ValueError):
                    sources.read_suites(self.root)
                self.suites["model-tests"].pop()

    def test_rejects_symlinked_source_and_manifest(self):
        (self.root / "Tests/Link.swift").symlink_to("main.swift")
        self.suites["model-tests"].append("Tests/Link.swift")
        self.write_manifest()
        with self.assertRaises(ValueError):
            sources.read_suites(self.root)
        self.manifest.rename(self.manifest.with_suffix(".bak"))
        self.manifest.symlink_to(self.manifest.with_suffix(".bak"))
        with self.assertRaises(ValueError):
            sources.read_suites(self.root)

    def test_requires_both_suites_and_each_required_input(self):
        self.suites["store-tests"].remove("GameJournal/Store.swift")
        self.write_manifest()
        with self.assertRaises(ValueError):
            sources.read_suites(self.root)
        del self.suites["store-tests"]
        self.write_manifest()
        with self.assertRaises(ValueError):
            sources.read_suites(self.root)

    def test_rejects_duplicate_keys_and_inputs(self):
        self.manifest.write_text('{"model-tests":[],"model-tests":[],"store-tests":[]}')
        with self.assertRaisesRegex(ValueError, "duplicate suite"):
            sources.read_suites(self.root)
        self.suites["store-tests"].append("GameJournal/Store.swift")
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, "duplicates"):
            sources.read_suites(self.root)
