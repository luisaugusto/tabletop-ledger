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
