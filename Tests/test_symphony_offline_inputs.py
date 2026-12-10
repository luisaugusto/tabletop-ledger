import pathlib
import runpy
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "tools/symphony/test-ticket"
TEST_TOOL = runpy.run_path(str(SCRIPT))
STAGE = TEST_TOOL["stage_suite"]
OVERLAYS = TEST_TOOL["OVERLAYS"]


class OfflineInputsTests(unittest.TestCase):
    def fixture(self, root, missing=None):
        runtime, candidate, suite = (root / name for name in ("runtime", "candidate", "suite"))
        for name in ("config", "deps", "lib", "priv", "test", "_build/test/lib"):
            (runtime / name).mkdir(parents=True)
        for name in ("mix.exs", "mix.lock"):
            (runtime / name).write_text("")
        candidate.mkdir()
        suite.mkdir()
        for name, dest in OVERLAYS.items():
            target = runtime / dest
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("trusted baseline")
            if name != missing:
                (candidate / name).write_text("candidate input")
        return runtime, candidate, suite

    def test_required_inputs_overlay_the_trusted_baseline(self):
        with tempfile.TemporaryDirectory() as tmp:
            runtime, candidate, suite = self.fixture(pathlib.Path(tmp))
            STAGE(runtime, candidate, suite)
            for dest in OVERLAYS.values():
                self.assertEqual((suite / dest).read_text(), "candidate input")

    def test_missing_adapter_or_suite_is_not_replaced_by_baseline(self):
        for missing in OVERLAYS:
            with self.subTest(missing=missing), tempfile.TemporaryDirectory() as tmp:
                runtime, candidate, suite = self.fixture(pathlib.Path(tmp), missing)
                with self.assertRaisesRegex(ValueError, "required adapter test input"):
                    STAGE(runtime, candidate, suite)


if __name__ == "__main__":
    unittest.main()
