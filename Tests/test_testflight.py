from contextlib import redirect_stdout
from datetime import date
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit
import zipfile


REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts/ci"))

import testflight
from testflight_inputs import APP, PROJECT, SCHEME, fingerprint


TODAY = date(2026, 12, 8).isoformat()
YESTERDAY = date(2026, 12, 7).isoformat()
SCHEME_PATH = f"{PROJECT}/xcshareddata/xcschemes/{SCHEME}.xcscheme"
PROJECT_PATH = f"{PROJECT}/project.pbxproj"
FIXTURE_OBJECT_ID = "FFFFFFFFFFFFFFFFFFFF0001"


def scratch_directory():
    parent = REPO / "build/ci"
    parent.mkdir(parents=True, exist_ok=True)
    return tempfile.TemporaryDirectory(prefix="testflight-fixtures-", dir=parent)


def load_workflow(filename):
    # Use the macOS runner's bundled Ruby YAML parser without installing PyYAML.
    workflow = json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
        input=(REPO / ".github/workflows" / filename).read_bytes(),
    ))
    # YAML 1.1 parses the unquoted Actions key "on" as boolean true.
    if "true" in workflow:
        workflow["on"] = workflow.pop("true")
    return workflow


class TestFlightWorkflowTests(unittest.TestCase):
    def test_monday_candidate_passes_only_the_declared_production_secrets(self):
        candidate = load_workflow("monday-release.yml")["jobs"]["candidate"]
        delivery = load_workflow("testflight.yml")
        self.assertEqual(candidate["uses"], "./.github/workflows/testflight.yml")
        self.assertIs(candidate["with"]["release_candidate"], True)
        self.assertNotIn("environment", candidate)
        upload = delivery["jobs"]["upload"]
        self.assertEqual(upload["environment"], "testflight-production")

        api = {"ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY"}
        signing = {
            "APPLE_DISTRIBUTION_P12_BASE64", "APPLE_DISTRIBUTION_P12_PASSWORD",
            "APPLE_PROVISIONING_PROFILE_BASE64",
        }
        expected = {name: "${{ secrets." + name + " }}" for name in api | signing}
        self.assertEqual(candidate.get("secrets"), expected)
        declarations = delivery["on"]["workflow_call"].get("secrets", {})
        self.assertEqual(set(declarations), set(expected))
        for name in expected:
            self.assertIs(declarations[name]["required"], True, name)

        plan = next(step for step in upload["steps"] if step.get("id") == "plan")
        for name in api:
            self.assertEqual(plan["env"][name], expected[name])
        self.assertTrue(signing.isdisjoint(plan["env"]))


class AppLookupTests(unittest.TestCase):
    def test_selects_exact_production_bundle_from_prefix_matches(self):
        preview = {"id": "preview", "attributes": {"bundleId": APP + ".preview"}}
        production = {"id": "production", "attributes": {"bundleId": APP}}
        with patch.object(testflight.AppStore, "list", return_value=iter([preview, production])) as apps:
            store = testflight.AppStore(Path("unused.p8"), "KEYID", "issuer")
        self.assertEqual(store.app, "production")
        apps.assert_called_once_with("apps", {"filter[bundleId]": APP})

    def test_rejects_missing_or_duplicate_exact_production_bundles(self):
        preview = {"id": "preview", "attributes": {"bundleId": APP + ".preview"}}
        production = {"id": "production", "attributes": {"bundleId": APP}}
        duplicate = {"id": "duplicate", "attributes": {"bundleId": APP}}
        for rows, count in (([], 0), ([preview], 0), ([production, duplicate], 2)):
            with self.subTest(rows=rows), patch.object(testflight.AppStore, "list", return_value=iter(rows)):
                with self.assertRaisesRegex(ValueError, f"exactly one .* found {count}"):
                    testflight.AppStore(Path("unused.p8"), "KEYID", "issuer")


class FingerprintTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.tracked = set()
        for name in (PROJECT_PATH, SCHEME_PATH, "GameJournal/Info.plist", "GameJournal/GameJournal.entitlements"):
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

    def test_excludes_documentation_non_app_sources_ci_and_test_edits(self):
        before = self.digest()
        for name in ("README.md", "docs/testflight.md", "Examples/Mock.swift", "CONTRIBUTING.md",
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
            ("GameJournal/GameJournal.entitlements", plistlib.dumps({"com.apple.developer.icloud-services": []}).decode()),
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
        project = (self.root / PROJECT_PATH).read_text()
        self.assertNotIn(FIXTURE_OBJECT_ID, project)
        project = project.replace(
            "B00000000000000000000091 = {isa = XCBuildConfiguration;",
            f"B00000000000000000000091 = {{isa = XCBuildConfiguration; baseConfigurationReference = {FIXTURE_OBJECT_ID};",
        ).replace("objects = {", f"objects = {{ {FIXTURE_OBJECT_ID} = {{isa = PBXFileReference; "
                  'path = Config/Release.xcconfig; sourceTree = SOURCE_ROOT; };')
        self.put(PROJECT_PATH, project)
        self.put("Config/Release.xcconfig", '#include "Common.xcconfig"')
        self.put("Config/Common.xcconfig", '#include "Base.xcconfig"')
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 5.0")
        before = self.digest()
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 6.0")
        self.assertNotEqual(before, self.digest())

    def test_archive_file_list_fingerprints_inputs_relative_to_the_project_root(self):
        project = (self.root / PROJECT_PATH).read_text()
        self.assertNotIn(FIXTURE_OBJECT_ID, project)
        project = project.replace(
            "C00000000000000000000007); buildRules", f"C00000000000000000000007,{FIXTURE_OBJECT_ID}); buildRules"
        ).replace(
            "objects = {",
            f'objects = {{ {FIXTURE_OBJECT_ID} = {{isa = PBXShellScriptBuildPhase; '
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
        "usesNonExemptEncryption": False, "expired": False,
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
                                   "CFBundleShortVersionString": intent["version"],
                                   "CFBundleExecutable": SCHEME, **declaration}))


def intent_zip(intent):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr(testflight.INTENT, json.dumps(intent))
    return buffer.getvalue()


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

    def test_daily_does_not_take_a_weekly_reservation_with_identical_inputs(self):
        self.intents["5"] = dict(current("b"), build="5", reserved=TODAY, week=YESTERDAY)
        self.assertEqual(self.plan("b")[0], "daily-limit")
        self.assertEqual(self.plan("b", scheduled=False)[1]["build"], "6")


class ReleaseCandidateTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        self.path = root / testflight.INTENT
        self.summary = root / "summary.md"
        self.outputs = root / "outputs"
        self.env = {"GITHUB_RUN_ID": "42", "GITHUB_OUTPUT": str(self.outputs), "GITHUB_STEP_SUMMARY": str(self.summary)}
        self.draft = {"versionString": "0.1.0", "platform": "IOS", "appVersionState": "PREPARE_FOR_SUBMISSION"}
        self.store = fixture_store({"apps/app/appStoreVersions": [{"attributes": self.draft}]})
        self.store.builds = Mock(return_value=[])
        self.store.matches_version = Mock(return_value=True)
        self.intents = Mock(spec=testflight.Intents)
        self.intents.json.return_value = {"path": testflight.RELEASE_WORKFLOW, "created_at": f"{TODAY}T02:00:00Z"}
        self.intents.weekly.return_value = None
        self.intents.get.return_value = None
        self.saved = dict(current("a", "a"), build="5", reserved=YESTERDAY, week=YESTERDAY)
        self.latest = current("b", "b")
        self.inputs = Mock(return_value=self.latest)
        self.git = Mock()

    def plan(self):
        with patch.object(testflight.os, "environ", self.env), \
             patch.object(testflight, "command", return_value=self.latest["sha"]), \
             patch.object(testflight, "archive_inputs", self.inputs), \
             patch.object(testflight.subprocess, "run", self.git), redirect_stdout(io.StringIO()):
            testflight.plan_release(self.store, self.path, self.intents)
        return json.loads(self.path.read_text())

    def test_pacific_week_changes_at_local_midnight_in_winter_and_summer(self):
        for before, start, previous, monday in (
            ("2026-12-07T07:59:59Z", "2026-12-07T08:00:00Z", "2026-11-30", "2026-12-07"),
            ("2026-07-06T06:59:59Z", "2026-07-06T07:00:00Z", "2026-06-29", "2026-07-06"),
        ):
            with self.subTest(monday=monday):
                self.assertEqual(testflight.pacific_monday(before).date().isoformat(), previous)
                self.assertEqual(testflight.pacific_monday(start).date().isoformat(), monday)

    def test_weekly_intent_lookup_uses_the_main_caller_and_covers_the_dst_change(self):
        monday = testflight.pacific_monday("2026-10-26T16:37:00Z")
        record = dict(self.saved, week="2026-10-26")
        trusted = {"id": 7, "event": "schedule", "head_branch": "main", "head_repository": {"id": 42}, "repository": {"id": 42}}
        runs = {"workflow_runs": [dict(trusted, id=6, event="pull_request"), dict(trusted, id=8, head_repository={"id": 12}), trusted]}
        artifacts = {"artifacts": [{"id": 12, "name": testflight.receipt_name("5"), "expired": False},
                                   {"id": 11, "name": testflight.artifact_name("5"), "expired": False}]}
        with patch.object(testflight, "request", side_effect=[json.dumps(runs), json.dumps(artifacts), intent_zip(record)]) as request:
            self.assertEqual(testflight.Intents("example/repo", 42, "fixture").weekly(monday), record)
        workflow, run, download = [urlsplit(call.args[0]) for call in request.call_args_list]
        self.assertTrue(workflow.path.endswith("actions/workflows/monday-release.yml/runs"))
        self.assertEqual(parse_qs(workflow.query)["created"], ["2026-10-26T07:00:00Z..2026-11-02T07:59:59Z"])
        self.assertTrue(run.path.endswith("actions/runs/7/artifacts"))
        self.assertTrue(download.path.endswith("actions/artifacts/11/zip"))

    def test_fresh_week_uses_latest_main_and_skips_reserved_daily_numbers(self):
        self.store.builds.return_value = [build(4, day=TODAY)]
        self.intents.get.side_effect = [dict(self.latest, build="5", reserved=TODAY), None]
        intent = self.plan()
        self.assertEqual((intent["build"], intent["week"], intent["sha"]), ("6", YESTERDAY, self.latest["sha"]))
        self.assertIn("reserve=true", self.outputs.read_text())
        for detail in ("0.1.0 (6)", self.latest["sha"], "https://appstoreconnect.apple.com/apps/app/distribution"):
            self.assertIn(detail, self.summary.read_text())
        self.store.write.assert_not_called()

    def test_unaccepted_retry_keeps_the_original_commit_version_and_number(self):
        self.latest["version"] = "0.2.0"
        self.intents.weekly.return_value = self.saved
        self.assertEqual(self.plan(), self.saved)
        self.inputs.assert_not_called()
        self.git.assert_called_once_with(["git", "merge-base", "--is-ancestor", self.saved["sha"], self.latest["sha"]], check=True)
        self.assertIn("upload=true\nreserve=false", self.outputs.read_text())

    def test_visible_or_acknowledged_upload_resumes_confirmation_without_signing(self):
        self.intents.weekly.return_value = self.saved
        for received, receipt in (([build(5, "PROCESSING")], None), ([], self.saved)):
            with self.subTest(visible=bool(received)):
                self.outputs.unlink(missing_ok=True)
                self.store.builds.return_value = received
                self.intents.get.return_value = receipt
                self.assertEqual(self.plan(), self.saved)
                self.assertIn("upload=false\nreserve=false", self.outputs.read_text())
                self.assertIn("confirm=true", self.outputs.read_text())
        self.inputs.assert_not_called()
        self.assertIn("Already uploaded", self.summary.read_text())
        self.assertNotIn("Ready to select", self.summary.read_text())

    def test_unavailable_marketing_version_stops_before_reserving(self):
        for fields in ({"versionString": "0.2.0"}, {"platform": "MAC_OS"}, {"appVersionState": "READY_FOR_DISTRIBUTION"}):
            with self.subTest(fields=fields), patch.dict(self.draft, fields):
                with self.assertRaisesRegex(ValueError, "App Store version 0.1.0 is unavailable for build selection"):
                    self.plan()
        self.store.builds.assert_not_called()
        self.assertFalse(self.path.exists())
        self.store.write.assert_not_called()

    def test_retry_stops_when_another_version_uses_the_reserved_number(self):
        self.intents.weekly.return_value = self.saved
        self.store.builds.return_value = [build(5)]
        self.store.matches_version.return_value = False
        with self.assertRaisesRegex(ValueError, "belongs to a different version or platform"):
            self.plan()
        self.assertFalse(self.outputs.exists())

    def test_ready_requires_processing_compliance_and_an_editable_version(self):
        self.store.builds.return_value = [build(5, "PROCESSING")]
        with self.assertRaisesRegex(TimeoutError, "has not confirmed processing"):
            testflight.confirm_release(self.store, self.saved, timeout=0)
        processed = build(5)
        self.store.builds.return_value = [processed]
        for fields, error in (({"usesNonExemptEncryption": None}, "Export Compliance"),
                              ({"expired": True}, "unavailable"), ({"buildAudienceType": "INTERNAL_ONLY"}, "unavailable")):
            with self.subTest(fields=fields), patch.dict(processed["attributes"], fields):
                with self.assertRaisesRegex(ValueError, error):
                    testflight.confirm_release(self.store, self.saved)
        with patch.dict(self.draft, appVersionState="WAITING_FOR_REVIEW"):
            with self.assertRaisesRegex(ValueError, "WAITING_FOR_REVIEW"):
                testflight.confirm_release(self.store, self.saved)
        self.assertEqual(testflight.confirm_release(self.store, self.saved), processed)
        self.store.write.assert_not_called()


class DeliveryTests(unittest.TestCase):
    archive_env = {"APPLE_TEAM_ID": "TEAM", "TESTFLIGHT_PROFILE_UUID": "PROFILE",
                   "ASC_KEY_ID": "KEY", "ASC_ISSUER_ID": "ISSUER"}
    archive_build_version = "    platform IOS\n       minos 17.0\n         sdk 27.0"

    def setUp(self):
        scoped = patch.object(testflight, "temporary_app_settings")
        self.scoped_settings = scoped.start()
        self.addCleanup(scoped.stop)

    def test_intent_is_read_only_from_a_trusted_main_run(self):
        source = {"head_branch": "main", "head_repository_id": 42, "repository_id": 42}
        artifacts = {"total_count": 2, "artifacts": [
            {"id": 1, "expired": False, "workflow_run": dict(source, id=100)},
            {"id": 2, "expired": False, "workflow_run": dict(source, id=101)},
        ]}
        intent = dict(current("a"), build="5", reserved=TODAY)
        responses = [json.dumps(record).encode() for record in (artifacts, {"event": "pull_request"},
                                                               {"event": "workflow_dispatch"})]
        with patch.object(testflight, "request", side_effect=[*responses, intent_zip(intent)]) as request:
            self.assertEqual(testflight.Intents("example/repo", "42", "fixture").get("5"), intent)
        self.assertTrue(request.call_args.args[0].endswith("actions/artifacts/2/zip"))

    def test_standard_archive_upload_uses_the_reserved_build(self):
        intent = dict(current("a"), build="5")
        with scratch_directory() as directory:
            scratch = Path(directory)
            write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
            with patch.object(testflight.os, "environ", self.archive_env), \
                 patch.object(testflight, "command", side_effect=[intent["sha"], self.archive_build_version]) as command, \
                 patch.object(testflight.subprocess, "run") as run:
                testflight.archive_and_upload(intent, scratch / "synthetic-key.p8", scratch)
            executable = scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app" / SCHEME
            command.assert_called_with("xcrun", "vtool", "-show-build", str(executable))
            options = plistlib.loads((scratch / "ExportOptions.plist").read_bytes())
            self.assertEqual((options["method"], options["destination"]), ("app-store-connect", "upload"))
            self.assertFalse(options["manageAppVersionAndBuildNumber"])
            self.assertFalse(options["testFlightInternalTestingOnly"])
            archive, validate, upload = [call.args[0] for call in run.call_args_list]
            settings = self.scoped_settings.call_args.args[2]
            self.assertEqual(settings["CURRENT_PROJECT_VERSION"], "5")
            self.assertEqual(settings["PROVISIONING_PROFILE_SPECIFIER"], "PROFILE")
            self.assertFalse(any("=" in argument and argument.split("=")[0] in settings for argument in archive))
            self.assertFalse(any(argument.startswith("MARKETING_VERSION=") for argument in archive))
            self.assertEqual(validate[:4], ["codesign", "--verify", "--deep", "--strict"])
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

    def test_archive_requires_device_ios_sdk_27_before_upload(self):
        intent = dict(current("a"), build="5")
        for build_version in (self.archive_build_version.replace("27.0", "26.5"),
                              self.archive_build_version.replace("IOS", "IOSSIMULATOR"),
                              self.archive_build_version.replace("27.0", "unknown"), ""):
            with self.subTest(build_version=build_version), scratch_directory() as directory:
                scratch = Path(directory)
                write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
                with patch.object(testflight.os, "environ", self.archive_env), \
                     patch.object(testflight, "command", side_effect=[intent["sha"], build_version]), \
                     patch.object(testflight.subprocess, "run") as run:
                    with self.assertRaisesRegex(ValueError, "iOS 27 SDK or later"):
                        testflight.archive_and_upload(intent, scratch / "synthetic-key.p8", scratch)
                run.assert_called_once()
                self.assertIn("archive", run.call_args.args[0])
                self.assertFalse((scratch / "ExportOptions.plist").exists())

    def test_invalid_archive_signature_stops_before_upload(self):
        intent = dict(current("a"), build="5")
        with scratch_directory() as directory:
            scratch = Path(directory)
            write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
            failure = testflight.subprocess.CalledProcessError(1, ["codesign"])
            with patch.object(testflight.os, "environ", self.archive_env), \
                 patch.object(testflight, "command", side_effect=[intent["sha"], self.archive_build_version]), \
                 patch.object(testflight.subprocess, "run", side_effect=[None, failure]) as run:
                with self.assertRaisesRegex(ValueError, "signature failed validation. Verify production signing"):
                    testflight.archive_and_upload(intent, scratch / "synthetic-key.p8", scratch)
            self.assertEqual(run.call_count, 2)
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
