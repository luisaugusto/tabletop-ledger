import json
import pathlib
import runpy
import tempfile
import unittest
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = runpy.run_path(str(ROOT / "tools/symphony/compile-ticket"))
LOCK = SCRIPT["LOCK"]


class SymphonySwiftPMTests(unittest.TestCase):
    def setUp(self):
        self.raw = (ROOT / LOCK).read_bytes()
        self.revision, self.version = SCRIPT["pin"](self.raw)

    def test_unapproved_url_and_added_pins_are_rejected(self):
        data = json.loads(self.raw)
        data["pins"][0]["location"] = "https://example.com/package.git"
        with self.assertRaisesRegex(ValueError, "unapproved"):
            SCRIPT["pin"](json.dumps(data))
        data = json.loads(self.raw)
        data["pins"].append(data["pins"][0])
        with self.assertRaisesRegex(ValueError, "approved PostHog"):
            SCRIPT["pin"](json.dumps(data))

    def test_prepare_reads_committed_lock_and_skips_fetch_on_cache_hit(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
            SCRIPT["subprocess"], "check_output", return_value=self.raw
        ) as git_show, patch.object(
            SCRIPT["subprocess"], "run"
        ) as run:
            run.return_value.returncode = 0
            run.return_value.stdout = self.revision + "\n"
            root = pathlib.Path(tmp)
            mirror = SCRIPT["prepare"](root, root / "cache")
            self.assertEqual(mirror, SCRIPT["mirror_path"](root / "cache", self.revision, self.version))
            self.assertIn(f"HEAD:{LOCK}", git_show.call_args.args[0])
            self.assertEqual(run.call_count, 1)
            self.assertIn("rev-parse", run.call_args.args[0])

    def test_wrong_upstream_revision_is_never_cached(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
            SCRIPT["subprocess"], "check_output", return_value=self.raw
        ), patch.object(SCRIPT["subprocess"], "run") as run:
            run.return_value.returncode = 0
            run.return_value.stdout = "0" * 40
            root = pathlib.Path(tmp)
            with self.assertRaisesRegex(ValueError, "does not match"):
                SCRIPT["prepare"](root, root / "cache")
            fetch = next(call for call in run.call_args_list if "fetch" in call.args[0])
            self.assertIn(SCRIPT["URL"], fetch.args[0])
            self.assertIn("http.followRedirects=false", fetch.args[0])
            self.assertEqual("https", fetch.kwargs["env"]["GIT_ALLOW_PROTOCOL"])
            self.assertEqual([], list((root / "cache").iterdir()))

    def test_missing_pin_does_not_run_xcode(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
            SCRIPT["subprocess"], "call"
        ) as call:
            root = pathlib.Path(tmp)
            (root / LOCK).parent.mkdir(parents=True)
            (root / LOCK).write_bytes(self.raw)
            with self.assertRaisesRegex(ValueError, "not cached"):
                SCRIPT["compile_ticket"](root, root / "cache")
            call.assert_not_called()

    def test_xcode_uses_only_the_local_mirror_in_both_modes(self):
        with tempfile.TemporaryDirectory(prefix="Ledger with spaces ") as tmp, patch.object(
            SCRIPT["subprocess"], "run"
        ) as run, patch.object(SCRIPT["subprocess"], "call", return_value=0) as call, patch.object(
            SCRIPT["subprocess"], "check_output", return_value=json.dumps({"objects": {"posthog": {
                "isa": "XCRemoteSwiftPackageReference", "repositoryURL": SCRIPT["URL"],
                "requirement": {"kind": "exactVersion", "version": self.version},
            }}})
        ):
            root = pathlib.Path(tmp)
            (root / LOCK).parent.mkdir(parents=True)
            (root / LOCK).write_bytes(self.raw)
            run.return_value.returncode = 0
            run.return_value.stdout = self.revision
            for already_sandboxed in (False, True):
                self.assertEqual(0, SCRIPT["compile_ticket"](root, root / "cache", already_sandboxed=already_sandboxed))
                cmd, env = call.call_args.args[0], call.call_args.kwargs["env"]
                self.assertEqual(cmd[0], "/usr/bin/xcodebuild" if already_sandboxed else "/usr/bin/sandbox-exec")
                self.assertEqual("file", env["GIT_ALLOW_PROTOCOL"])
                self.assertIn("%20", env["GIT_CONFIG_KEY_0"])
                self.assertEqual(SCRIPT["URL"], env["GIT_CONFIG_VALUE_0"])
                self.assertIn("-disableAutomaticPackageResolution", cmd)
