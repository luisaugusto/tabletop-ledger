import base64
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest

from scripts.ci import preview_catalog as catalog


PROJECT = "fixture-ledger"
APP_ID = "1:123456789:ios:ab12cd34"
FIREBASE = {
    "BUNDLE_ID": catalog.BUNDLE,
    "PROJECT_ID": PROJECT,
    "GOOGLE_APP_ID": APP_ID,
    "GCM_SENDER_ID": "123456789",
    "API_KEY": "AIza" + "x" * 35,
    "PLIST_VERSION": "1",
}
SIGNED = {
    "application-identifier": "TEAM." + catalog.BUNDLE,
    "com.apple.developer.team-identifier": "TEAM",
    "com.apple.developer.icloud-container-identifiers": [catalog.CLOUD],
    "com.apple.developer.icloud-services": ["CloudKit"],
    "get-task-allow": False,
    "beta-reports-active": True,
    catalog.ATTEST: "production",
}


def encode(config):
    return base64.b64encode(plistlib.dumps(config)).decode()


class PreviewCatalogTests(unittest.TestCase):
    def test_exact_registration_and_client_options_only(self):
        config = catalog.firebase_config(encode(dict(FIREBASE, unexpected="discard")), PROJECT, APP_ID)
        self.assertEqual(config, FIREBASE)
        for changes in (
            {"BUNDLE_ID": "app.luis.GameJournal"}, {"GCM_SENDER_ID": "123"},
            {"GOOGLE_APP_ID": "1:123456789:ios:ff"}, {"PROJECT_ID": "other-project"},
            {"API_KEY": ""}, {"API_KEY": ["invalid"]},
        ):
            with self.subTest(fields=list(changes)), self.assertRaises(ValueError):
                catalog.firebase_config(encode(dict(FIREBASE, **changes)), PROJECT, APP_ID)
        for encoded, project, app in (
            ("", PROJECT, APP_ID), ("!!", PROJECT, APP_ID),
            (encode([]), PROJECT, APP_ID), (encode(FIREBASE), "", APP_ID),
            (encode(FIREBASE), PROJECT, ""), (encode(FIREBASE), PROJECT, "1:123456789:web:ff"),
        ):
            with self.assertRaises(ValueError) as error:
                catalog.firebase_config(encoded, project, app)
            self.assertNotIn(FIREBASE["API_KEY"], str(error.exception))

    def test_distribution_profile_and_signed_app_reject_identity_or_capability_drift(self):
        catalog.verify_profile({"Entitlements": SIGNED}, "TEAM")
        allowed = {**SIGNED, catalog.ATTEST: ["production"]}
        catalog.verify_profile({"Entitlements": allowed}, "TEAM")
        with self.assertRaises(ValueError):
            catalog.verify_entitlements(allowed, "TEAM", profile=False)
        for change in ({"ProvisionedDevices": ["fixture"]}, {"ProvisionsAllDevices": True},
                       {"Entitlements": dict(SIGNED, **{"beta-reports-active": False})}):
            with self.assertRaises(ValueError):
                catalog.verify_profile({"Entitlements": SIGNED, **change}, "TEAM")
        for key, wrong in (
            ("application-identifier", "TEAM.app.luis.GameJournal"),
            ("com.apple.developer.team-identifier", "OTHER"),
            ("get-task-allow", True), (catalog.ATTEST, "development"),
            ("com.apple.developer.icloud-container-identifiers", [catalog.CLOUD, "iCloud.app.luis.GameJournal"]),
            ("com.apple.developer.icloud-services", ["CloudDocuments"]),
        ):
            for profile in (True, False):
                with self.subTest(key=key, profile=profile), self.assertRaises(ValueError):
                    catalog.verify_entitlements({**SIGNED, key: wrong}, "TEAM", profile=profile)
        missing = SIGNED.copy()
        del missing[catalog.ATTEST]
        with self.assertRaises(ValueError):
            catalog.verify_profile({"Entitlements": missing}, "TEAM")

    def test_temporary_inputs_and_archived_configuration(self):
        with TemporaryDirectory() as temp:
            source = Path(temp)
            app = source / "GameJournal"
            app.mkdir()
            original = {"JournalCloudContainer": "$(ICLOUD_CONTAINER_IDENTIFIER)", "Existing": "value"}
            capabilities = {"com.apple.developer.icloud-services": ["CloudKit"]}
            (app / "Info.plist").write_bytes(plistlib.dumps(original))
            (app / "GameJournal.entitlements").write_bytes(plistlib.dumps(capabilities))
            directory = source / "private"
            sha = catalog.prepare(directory, source, {
                "PREVIEW_GOOGLE_SERVICE_INFO_BASE64": encode(FIREBASE),
                "PREVIEW_FIREBASE_PROJECT_ID": PROJECT, "PREVIEW_FIREBASE_APP_ID": APP_ID,
            })
            self.assertEqual(plistlib.loads((app / "Info.plist").read_bytes()), original)
            self.assertEqual(plistlib.loads((app / "GameJournal.entitlements").read_bytes()), capabilities)
            self.assertEqual(plistlib.loads((directory / "Preview.entitlements").read_bytes()),
                             {**capabilities, catalog.ATTEST: "production"})
            info = plistlib.loads((directory / "PreviewInfo.plist").read_bytes())
            self.assertEqual(info["Existing"], "value")
            self.assertEqual(info["LedgerPreviewCatalogSHA256"], sha)
            self.assertIs(info[catalog.FLAG], True)

            # Simulate Xcode expansion and conversion to a binary plist.
            product = source / "GameJournal.app"
            product.mkdir()
            self.assertEqual(info["LedgerPreviewCatalogConditions"], "$(SWIFT_ACTIVE_COMPILATION_CONDITIONS)")
            info.update(CFBundleIdentifier=catalog.BUNDLE, JournalCloudContainer=catalog.CLOUD,
                        CFBundleDisplayName="Ledger Preview", LedgerPreviewCatalogConditions=catalog.FLAG)
            resource = product / catalog.CONFIG
            config = plistlib.loads((directory / catalog.CONFIG).read_bytes())
            resource.write_bytes(plistlib.dumps(config, fmt=plistlib.FMT_BINARY))
            for change in ({"CFBundleIdentifier": "app.luis.GameJournal"},
                           {"JournalCloudContainer": "iCloud.app.luis.GameJournal"},
                           {"LedgerPreviewCatalogConditions": "DEBUG " + catalog.FLAG},
                           {"LedgerPreviewCatalogConditions": "UNRELATED"},
                           {catalog.FLAG: False}, {"LedgerPreviewCatalogSHA256": "0" * 64}):
                (product / "Info.plist").write_bytes(plistlib.dumps({**info, **change}))
                with self.assertRaises(ValueError):
                    catalog.verify_archive(product, SIGNED, "TEAM", sha)
            (product / "Info.plist").write_bytes(plistlib.dumps(info))
            catalog.verify_archive(product, SIGNED, "TEAM", sha)
            changed = dict(FIREBASE, API_KEY="AIza" + "y" * 35)
            self.assertNotEqual(sha, catalog.digest(changed))
            resource.write_bytes(plistlib.dumps(changed))
            with self.assertRaises(ValueError):
                catalog.verify_archive(product, SIGNED, "TEAM", sha)
            resource.unlink()
            with self.assertRaises(ValueError):
                catalog.verify_archive(product, SIGNED, "TEAM", sha)
