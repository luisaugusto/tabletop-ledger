from datetime import date
import io
import json
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile


REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts/ci"))

import testflight
from testflight_inputs import APP, PROJECT, SCHEME, fingerprint


TODAY = date(2026, 12, 8).isoformat()
YESTERDAY = date(2026, 12, 7).isoformat()
SCHEME_PATH = f"{PROJECT}/xcshareddata/xcschemes/{SCHEME}.xcscheme"
PROJECT_PATH = f"{PROJECT}/project.pbxproj"


def scratch_directory():
    parent = REPO / "build/ci"
    parent.mkdir(parents=True, exist_ok=True)
    return tempfile.TemporaryDirectory(prefix="testflight-fixtures-", dir=parent)


class FingerprintTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.tracked = set()
        for name in (PROJECT_PATH, SCHEME_PATH, "GameJournal/Info.plist"):
            self.put(name, (REPO / name).read_text())
        self.put("GameJournal/Models.swift", "struct Game {}")
        self.put("GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png", "synthetic asset")
        self.put("GameJournal/TabletopLaunchScreen.storyboard", "synthetic resource")

    def put(self, name, contents):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(contents)
        self.tracked.add(name)

    def digest(self, toolchain="Xcode fixture"):
        value, configuration = fingerprint(self.root, sorted(self.tracked), [toolchain], "TEAM")
        self.assertEqual(configuration, "Release")
        return value

    def test_excludes_documentation_sym_workflow_and_test_edits(self):
        before = self.digest()
        for name in ("README.md", "docs/testflight.md", ".symphony-design/mock.swift", "WORKFLOW.md",
                     ".github/workflows/testflight.yml", "scripts/ci/foundation-tests.sh", "Tests/iOS/NewTests.swift",
                     "GameJournal/README.md"):
            self.put(name, "unshipped edit")
        project = (self.root / PROJECT_PATH).read_text()
        self.put(PROJECT_PATH, project.replace("app.luis.GameJournal.Tests", "app.luis.NewTestBundle")
                 .replace("LastUpgradeCheck = 1600", "LastUpgradeCheck = 2700"))
        scheme = (self.root / SCHEME_PATH).read_text()
        self.put(SCHEME_PATH, scheme.replace('buildForTesting="YES"', 'buildForTesting="NO"')
                 .replace('codeCoverageEnabled="YES"', 'codeCoverageEnabled="NO"'))
        self.assertEqual(before, self.digest())

    def test_source_assets_resources_project_dependencies_and_toolchain_change_digest(self):
        before = self.digest()
        for name, contents in (
            ("GameJournal/Models.swift", "struct UpdatedGame {}"),
            ("GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png", "new asset"),
            ("GameJournal/TabletopLaunchScreen.storyboard", "new resource"),
            ("GameJournal/Info.plist", plistlib.dumps({"ITSAppUsesNonExemptEncryption": True}).decode()),
            (f"{PROJECT}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", '{"pins": []}'),
            (PROJECT_PATH, (self.root / PROJECT_PATH).read_text().replace('SWIFT_OPTIMIZATION_LEVEL = "-O"',
                                                                        'SWIFT_OPTIMIZATION_LEVEL = "-Osize"')),
        ):
            with self.subTest(name=name):
                self.put(name, contents)
                after = self.digest()
                self.assertNotEqual(before, after)
                before = after
        project = (self.root / PROJECT_PATH).read_text()
        self.put(PROJECT_PATH, project.replace('path = GameJournal; sourceTree', 'path = GameJournal/Moved; sourceTree'))
        moved = self.digest()
        self.assertNotEqual(before, moved)
        self.assertNotEqual(moved, self.digest("Upgraded Xcode fixture"))

    def test_archive_configuration_follows_nested_config_includes(self):
        project = (self.root / PROJECT_PATH).read_text().replace(
            "B00000000000000000000091 = {isa = XCBuildConfiguration;",
            "B00000000000000000000091 = {isa = XCBuildConfiguration; baseConfigurationReference = F00000000000000000000001;",
        ).replace("objects = {", "objects = { F00000000000000000000001 = {isa = PBXFileReference; "
                  'path = Config/Release.xcconfig; sourceTree = SOURCE_ROOT; };')
        self.put(PROJECT_PATH, project)
        self.put("Config/Release.xcconfig", '#include "Common.xcconfig"')
        self.put("Config/Common.xcconfig", '#include "Base.xcconfig"')
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 5.0")
        before = self.digest()
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 6.0")
        self.assertNotEqual(before, self.digest())

    def test_archive_file_list_fingerprints_inputs_relative_to_the_project_root(self):
        phase = "F00000000000000000000001"
        project = (self.root / PROJECT_PATH).read_text().replace(
            "C00000000000000000000007); buildRules", f"C00000000000000000000007,{phase}); buildRules"
        ).replace(
            "objects = {",
            f'objects = {{ {phase} = {{isa = PBXShellScriptBuildPhase; '
            'inputFileListPaths = ("$(SRCROOT)/Config/ArchiveInputs.xcfilelist"); };',
        )
        self.put(PROJECT_PATH, project)
        for prefix in ("$(PROJECT_DIR)", "${SOURCE_ROOT}", "$(SRCROOT)"):
            with self.subTest(prefix=prefix):
                self.put("Config/ArchiveInputs.xcfilelist", f"{prefix}/scripts/ci/archive-input.txt\n")
                self.put("scripts/ci/archive-input.txt", "original archive input")
                before = self.digest()
                self.put("scripts/ci/unreferenced.txt", "CI-only edit")
                self.assertEqual(before, self.digest())
                self.put("scripts/ci/archive-input.txt", "updated archive input")
                self.assertNotEqual(before, self.digest())


def build(number, state="VALID", day=YESTERDAY):
    return {"id": f"build-{number}", "attributes": {
        "version": str(number), "processingState": state, "uploadedDate": f"{day}T17:25:00Z",
        "usesNonExemptEncryption": False,
    }}


def current(digest, sha="a"):
    return {"bundle": APP, "version": "0.1.0", "build": None, "minimum": 2,
            "configuration": "Release", "fingerprint": digest * 64, "sha": sha * 40}


def notes(digest):
    return {"attributes": {"locale": "en-US", "whatsNew": f"{testflight.PROVENANCE}{digest * 64}"}}


def fixture_store(responses):
    store = testflight.AppStore.__new__(testflight.AppStore)
    store.app = "app"
    store.list = Mock(side_effect=lambda path, params=None: responses[path])
    store.write = Mock()
    return store


def write_archive_info(scratch, intent, **declaration):
    app = scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app/Info.plist"
    app.parent.mkdir(parents=True)
    app.write_bytes(plistlib.dumps({"CFBundleIdentifier": APP, "CFBundleVersion": intent["build"],
                                   "CFBundleShortVersionString": intent["version"], **declaration}))


class UploadPlanTests(unittest.TestCase):
    def setUp(self):
        self.last = build(4)
        self.store = Mock()
        self.store.builds.return_value = [self.last]
        self.store.notes.return_value = notes("a")
        self.intents = {}

    def plan(self, digest, sha="a", scheduled=True):
        return testflight.choose_upload(self.store, self.intents, current(digest, sha), "internal", scheduled, TODAY)

    def test_unchanged_and_ci_only_commits_skip(self):
        self.assertEqual(self.plan("a"), ("unchanged", None, self.last))
        self.assertEqual(self.plan("a", sha="b"), ("unchanged", None, self.last))

    def test_multiple_merges_are_batched_and_manual_can_upload_later_changes(self):
        decision, intent, _ = self.plan("d", sha="d")
        self.assertEqual(decision, "new")
        self.assertEqual((intent["build"], intent["sha"]), ("5", "d" * 40))
        self.store.builds.return_value.insert(0, build(5, day=TODAY))
        self.store.notes.return_value = notes("d")
        self.assertEqual(self.plan("e", sha="e")[0], "daily-limit")
        self.assertEqual(self.plan("e", sha="e", scheduled=False)[1]["build"], "6")

    def test_failed_upload_keeps_checkpoint_and_unaccepted_retry_reuses_reservation(self):
        _, intent, _ = self.plan("b", sha="b")
        self.intents["5"] = intent
        self.assertEqual(self.plan("a")[0], "unchanged")
        self.assertEqual(self.plan("b", sha="c"), ("retry", intent, None))
        self.assertEqual(self.plan("c")[0], "daily-limit")
        self.store.builds.return_value.insert(0, build(5, state="INVALID", day=TODAY))
        self.assertEqual(self.plan("a")[0], "unchanged")
        self.assertEqual(self.plan("b", scheduled=False)[1]["build"], "6")

    def test_partial_delivery_recovers_without_another_archive(self):
        _, intent, _ = self.plan("b", sha="b")
        self.intents["5"] = intent
        received = build(5, state="PROCESSING", day=TODAY)
        processed = build(5, day=TODAY)
        self.store.builds.side_effect = [[received, self.last], [received], [processed]]
        self.store.matches_version.return_value = True
        self.store.notes.return_value = notes("b")
        with patch.object(testflight.time, "sleep"):
            self.assertEqual(self.plan("b"), ("unchanged", None, processed))
        self.store.distribute.assert_called_once_with(processed, intent, "internal")

    def test_unmanaged_build_has_no_fingerprint_and_bootstraps(self):
        self.store.notes.return_value = None
        self.assertEqual(self.plan("a")[0], "new")


class DeliveryTests(unittest.TestCase):
    archive_env = {"APPLE_TEAM_ID": "TEAM", "TESTFLIGHT_PROFILE_UUID": "PROFILE",
                   "ASC_KEY_ID": "KEY", "ASC_ISSUER_ID": "ISSUER"}

    def test_intent_is_read_only_from_a_trusted_main_run(self):
        source = {"head_branch": "main", "head_repository_id": 42, "repository_id": 42}
        artifacts = {"total_count": 2, "artifacts": [
            {"id": 1, "expired": False, "workflow_run": dict(source, id=100)},
            {"id": 2, "expired": False, "workflow_run": dict(source, id=101)},
        ]}
        intent = dict(current("a"), build="5", reserved=TODAY)
        zipped = io.BytesIO()
        with zipfile.ZipFile(zipped, "w") as archive:
            archive.writestr(testflight.INTENT, json.dumps(intent))
        responses = [json.dumps(record).encode() for record in (artifacts, {"event": "pull_request"},
                                                               {"event": "workflow_dispatch"})]
        with patch.object(testflight, "request", side_effect=[*responses, zipped.getvalue()]) as request:
            self.assertEqual(testflight.Intents("example/repo", "42", "fixture").get("5"), intent)
        self.assertTrue(request.call_args.args[0].endswith("actions/artifacts/2/zip"))

    def test_standard_archive_upload_uses_the_reserved_build(self):
        intent = dict(current("a"), build="5")
        with scratch_directory() as directory:
            scratch = Path(directory)
            write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
            with patch.object(testflight.os, "environ", self.archive_env), \
                 patch.object(testflight, "command", return_value=intent["sha"]), \
                 patch.object(testflight.subprocess, "run") as run:
                testflight.archive_and_upload(intent, scratch / "synthetic-key.p8", scratch)
            options = plistlib.loads((scratch / "ExportOptions.plist").read_bytes())
            self.assertEqual((options["method"], options["destination"]), ("app-store-connect", "upload"))
            self.assertFalse(options["manageAppVersionAndBuildNumber"])
            self.assertFalse(options["testFlightInternalTestingOnly"])
            archive, upload = [call.args[0] for call in run.call_args_list]
            self.assertIn("CURRENT_PROJECT_VERSION=5", archive)
            self.assertIn("-exportArchive", upload)

    def test_archive_requires_boolean_false_for_export_compliance(self):
        intent = dict(current("a"), build="5")
        for declaration in ({}, {"ITSAppUsesNonExemptEncryption": True}, {"ITSAppUsesNonExemptEncryption": "NO"}):
            with self.subTest(declaration=declaration), scratch_directory() as directory:
                scratch = Path(directory)
                write_archive_info(scratch, intent, **declaration)
                with patch.object(testflight.os, "environ", self.archive_env), \
                     patch.object(testflight, "command", return_value=intent["sha"]), \
                     patch.object(testflight.subprocess, "run") as run:
                    with self.assertRaisesRegex(ValueError, "ITSAppUsesNonExemptEncryption as Boolean false"):
                        testflight.archive_and_upload(intent, scratch / "synthetic-key.p8", scratch)
                run.assert_called_once()
                self.assertIn("archive", run.call_args.args[0])
                self.assertFalse((scratch / "ExportOptions.plist").exists())

    def test_checkpoint_is_written_after_internal_group_assignment(self):
        store = testflight.AppStore.__new__(testflight.AppStore)
        store.app = "app"
        store.list = Mock(side_effect=[[{"id": "internal", "attributes": {"isInternalGroup": True}}], [], []])
        store.write = Mock()
        intent = dict(current("a"), build="5")
        store.distribute(build(5), intent, "internal")
        assign, checkpoint = [call.args for call in store.write.call_args_list]
        self.assertEqual(assign, ("betaGroups/internal/relationships/builds", [{"id": "build-5", "type": "builds"}]))
        self.assertEqual(checkpoint[0], "betaBuildLocalizations")
        self.assertIn(intent["fingerprint"], checkpoint[1]["attributes"]["whatsNew"])

    def test_reused_build_is_assigned_to_current_group_and_rerun_skips_duplicate_assignment(self):
        last = build(4)
        assigned_builds = []
        store = fixture_store({
            "builds": [last], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": group, "attributes": {"isInternalGroup": True}}
                                    for group in ("original", "replacement")],
            "betaGroups/replacement/builds": assigned_builds,
        })
        self.assertEqual(testflight.choose_upload(store, {}, current("a"), "replacement", True, TODAY),
                         ("unchanged", None, last))
        assigned_builds.append(last)
        self.assertEqual(testflight.choose_upload(store, {}, current("a", sha="b"), "replacement", True, TODAY),
                         ("unchanged", None, last))
        store.write.assert_called_once_with("betaGroups/replacement/relationships/builds", [{"type": "builds", "id": "build-4"}])

    def test_reuse_rejects_missing_and_external_groups(self):
        store = fixture_store({
            "builds": [build(4)], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "external", "attributes": {"isInternalGroup": False}}],
        })
        for group in ("missing", "external"):
            with self.subTest(group=group), self.assertRaisesRegex(ValueError, "Choose an internal beta group"):
                testflight.choose_upload(store, {}, current("a"), group, True, TODAY)
        store.write.assert_not_called()

    def test_reuse_honors_automatic_group_access(self):
        last = build(4)
        store = fixture_store({
            "builds": [last], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True, "hasAccessToAllBuilds": True}}],
        })
        self.assertEqual(testflight.choose_upload(store, {}, current("a"), "internal", True, TODAY),
                         ("unchanged", None, last))
        store.write.assert_not_called()

    def test_reuse_surfaces_group_assignment_failure(self):
        store = fixture_store({
            "builds": [build(4)], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True}}],
            "betaGroups/internal/builds": [],
        })
        store.write.side_effect = RuntimeError("Assignment failed")
        with self.assertRaisesRegex(RuntimeError, "Assignment failed"):
            testflight.choose_upload(store, {}, current("a"), "internal", True, TODAY)

    def test_unconfirmed_export_compliance_blocks_distribution_and_reuse(self):
        intent = dict(current("a"), build="5")
        for declaration in ({}, {"usesNonExemptEncryption": None}, {"usesNonExemptEncryption": True}):
            with self.subTest(declaration=declaration):
                processed = build(5)
                del processed["attributes"]["usesNonExemptEncryption"]
                processed["attributes"].update(declaration)
                store = fixture_store({
                    "builds": [processed], "builds/build-5/betaBuildLocalizations": [notes("a")],
                    "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True}}],
                })
                store.matches_version = Mock(return_value=True)
                with self.assertRaisesRegex(ValueError, "Check Export Compliance"):
                    testflight.publish(store, intent, "internal")
                with self.assertRaisesRegex(ValueError, "Check Export Compliance"):
                    testflight.choose_upload(store, {}, current("a"), "internal", True, TODAY)
                store.write.assert_not_called()

    def test_signature_preserves_leading_zeroes_and_removes_sign_padding(self):
        r = b"\0\x80" + b"\x01" * 31
        s = b"\x01"
        integers = bytes([2, len(r)]) + r + bytes([2, len(s)]) + s
        der = bytes([0x30, len(integers)]) + integers
        self.assertEqual(testflight.es256_signature(der), r[1:] + b"\0" * 31 + s)
