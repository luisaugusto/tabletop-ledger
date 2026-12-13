import copy
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from scripts.ci import app_signing


PROJECT = {
    "rootObject": "root",
    "objects": {
        "root": {"targets": ["app", "other"], "buildConfigurationList": "project-configs"},
        "app": {"name": "GameJournal", "isa": "PBXNativeTarget",
                "productType": "com.apple.product-type.application", "buildConfigurationList": "app-configs"},
        "other": {"name": "PostHog_PostHog", "buildConfigurationList": "package-configs"},
        "app-configs": {"buildConfigurations": ["app-debug", "app-release"]},
        "project-configs": {"buildConfigurations": ["project-release"]},
        "package-configs": {"buildConfigurations": ["package-release"]},
        "app-debug": {"name": "Debug", "buildSettings": {}},
        "app-release": {"name": "Release", "buildSettings": {
            "PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]": "Old profile",
            "CODE_SIGN_ENTITLEMENTS": "Existing.entitlements",
        }},
        "project-release": {"name": "Release", "buildSettings": {}},
        "package-release": {"name": "Release", "buildSettings": {}},
    },
}


class ScopedSigningTests(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / app_signing.PROJECT / "project.pbxproj"
        self.path.parent.mkdir()
        self.original = b"original OpenStep project\n"
        self.path.write_bytes(self.original)
        load = patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(PROJECT))
        load.start()
        self.addCleanup(load.stop)

    def test_scopes_archive_signing_to_app_release_and_keeps_entitlements(self):
        baseline = copy.deepcopy(PROJECT["objects"])
        values = app_signing.signing_values("TEAM", "PROFILE", "42")
        with app_signing.temporary_app_settings(self.root, "Release", values):
            contents = plistlib.loads(self.path.read_bytes())["objects"]
            release = contents.pop("app-release")["buildSettings"]
            baseline.pop("app-release")
            self.assertEqual(release, dict(values, CODE_SIGN_ENTITLEMENTS="Existing.entitlements"))
            self.assertEqual(contents, baseline)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_preview_keeps_identity_and_signing_off_command_line_and_restores_on_failure(self):
        def fail(arguments, **kwargs):
            self.assertFalse(any(argument.startswith(("PROVISIONING_", "CODE_SIGN_", "PRODUCT_BUNDLE_IDENTIFIER=")) for argument in arguments))
            current = plistlib.loads(self.path.read_bytes())["objects"]["app-release"]["buildSettings"]
            self.assertEqual(current["PRODUCT_BUNDLE_IDENTIFIER"], "app.example.preview")
            self.assertEqual(current["PROVISIONING_PROFILE_SPECIFIER"], "PROFILE")
            raise RuntimeError("fixture failure")

        with patch.object(app_signing.subprocess, "run", side_effect=fail),              self.assertRaisesRegex(RuntimeError, "fixture failure"):
            app_signing.archive_preview(self.root, "TEAM", "PROFILE", "42", "app.example.preview",
                                        "/tmp/unused.xcarchive", "/tmp/unused-derived")
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_refuses_a_symlinked_project_file(self):
        outside = self.root / "not-a-project"
        outside.write_bytes(b"never change")
        self.path.unlink()
        self.path.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "checkout-local"):
            with app_signing.temporary_app_settings(self.root, "Release", {}):
                self.fail("must not attempt to sign")
        self.assertEqual(outside.read_bytes(), b"never change")
