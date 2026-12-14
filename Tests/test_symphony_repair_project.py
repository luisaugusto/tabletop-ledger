import runpy
import tempfile
from unittest import mock
import unittest
from pathlib import Path


helpers = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools/symphony/local-simulator-test"))
allowed = helpers["repair_project_allowed"]
validate_packages = helpers["validate_repair_packages"]


class RepairProjectTests(unittest.TestCase):
    def test_accepts_default_roots_and_an_ordinary_build_file(self):
        self.assertTrue(allowed({
            "project": {"isa": "PBXProject", "projectDirPath": "", "projectRoot": ""},
            "file": {"isa": "PBXBuildFile", "fileRef": "swift-source"},
        }))

    def test_pinned_packages_must_match_trusted_source_target_and_lock(self):
        baseline = {
            "project": {"isa": "PBXProject", "packageReferences": ["posthog"]},
            "app": {"isa": "PBXNativeTarget", "packageProductDependencies": ["product"]},
            "posthog": {"isa": "XCRemoteSwiftPackageReference", "repositoryURL": "https://github.com/PostHog/posthog-ios.git"},
            "product": {"isa": "XCSwiftPackageProductDependency", "package": "posthog", "productName": "PostHog"},
        }
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(
            validate_packages.__globals__, project_objects=lambda _path: baseline
        ):
            trusted, candidate = (Path(tmp) / name for name in ("trusted", "candidate"))
            lock = helpers["PACKAGE_LOCK"]
            for root in (trusted, candidate):
                (root / lock).parent.mkdir(parents=True)
                (root / lock).write_bytes(b"exact pinned lock")
            self.assertTrue(validate_packages(candidate, baseline, trusted))
            self.assertFalse(allowed(baseline))
            self.assertTrue(allowed(baseline, allow_trusted_packages=True))
            settings = dict(baseline, script={"isa": "PBXShellScriptBuildPhase"})
            self.assertFalse(allowed(settings, allow_trusted_packages=True))
            for changed in (
                dict(baseline, other={"isa": "XCLocalSwiftPackageReference", "relativePath": "."}),
                dict(baseline, app={"isa": "PBXNativeTarget", "packageProductDependencies": ["product", "other"]}),
                dict(baseline, posthog=dict(baseline["posthog"], repositoryURL="https://example.invalid/package.git")),
                dict(baseline, product=dict(baseline["product"], productName="PostHogAI")),
            ):
                with self.subTest(changed=changed):
                    if "other" in changed and changed["other"]["isa"] == "XCLocalSwiftPackageReference":
                        self.assertFalse(allowed(changed, allow_trusted_packages=True))
                    else:
                        with self.assertRaisesRegex(ValueError, "changed"):
                            validate_packages(candidate, changed, trusted)
            (candidate / lock).write_bytes(b"changed resolved revision")
            with self.assertRaisesRegex(ValueError, "lock changed"):
                validate_packages(candidate, baseline, trusted)
            (candidate / lock).write_bytes(b"exact pinned lock")
            (candidate / lock).parent.joinpath("mirrors.json").write_text("{}")
            with self.assertRaisesRegex(ValueError, "additional"):
                validate_packages(candidate, baseline, trusted)

    def cloudkit_config(self, **overrides):
        settings = {
            "PRODUCT_BUNDLE_IDENTIFIER": "app.luis.GameJournal",
            "ICLOUD_CONTAINER_IDENTIFIER": "iCloud.$(PRODUCT_BUNDLE_IDENTIFIER)",
            "CODE_SIGN_ENTITLEMENTS": "GameJournal/GameJournal.entitlements",
            "CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]": "",
        }
        settings.update(overrides)
        return {"config": {"isa": "XCBuildConfiguration", "buildSettings": settings}}

    def test_accepts_app_cloudkit_settings_with_exact_values(self):
        self.assertTrue(allowed(self.cloudkit_config()))

    def test_rejects_other_cloudkit_values_or_targets(self):
        variants = (
            {"ICLOUD_CONTAINER_IDENTIFIER": "iCloud.com.other"},
            {"ICLOUD_CONTAINER_IDENTIFIER": ["iCloud.$(PRODUCT_BUNDLE_IDENTIFIER)"]},
            {"CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]": "../Other.entitlements"},
            {"PRODUCT_BUNDLE_IDENTIFIER": "app.luis.GameJournal.UITests"},
            {"CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]": ""},
            {"SWIFT_EXEC[sdk=iphonesimulator*]": "/tmp/compiler"},
        )
        for override in variants:
            with self.subTest(override=override):
                self.assertFalse(allowed(self.cloudkit_config(**override)))
        project = self.cloudkit_config()
        project["config"]["isa"] = "PBXProject"
        self.assertFalse(allowed(project))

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
