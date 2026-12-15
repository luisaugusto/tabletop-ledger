import base64
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))

import app_store_version as version
import testflight


CURRENT, NEXT = "1.0.1", "1.0.2"
MAIN, BRANCH_HEAD = "a" * 40, "b" * 40
BRANCH = f"automation/app-store-version-{NEXT}"
APP_VERSIONS = "/v1/apps/ledger/appStoreVersions"
PROJECT = re.sub(rb"(?<=MARKETING_VERSION = )[0-9.]+(?=;)", CURRENT.encode(),
                 (ROOT / version.PROJECT_FILE).read_bytes())
UPDATED = PROJECT.replace(b"MARKETING_VERSION = 1.0.1;", b"MARKETING_VERSION = 1.0.2;")


def app_version(state, number=CURRENT, platform="IOS", attribute="appVersionState"):
    return {"attributes": {"versionString": number, "platform": platform, attribute: state}}


def listing(*rows):
    return {"data": list(rows), "links": {}}


def content_file(contents):
    return {"type": "file", "encoding": "base64", "content": base64.encodebytes(contents).decode()}


class ProjectTests(unittest.TestCase):
    def test_bump_preserves_every_byte_except_two_production_versions(self):
        test_bundle = b"PRODUCT_BUNDLE_IDENTIFIER = app.luis.GameJournal.Tests;"
        fixture = PROJECT.replace(test_bundle, test_bundle + b" MARKETING_VERSION = 1.0.1;")
        bumped = version.bumped_project(fixture, CURRENT, NEXT)
        self.assertEqual(bumped, fixture.replace(b"MARKETING_VERSION = 1.0.1;", b"MARKETING_VERSION = 1.0.2;", 2))
        self.assertEqual(version.production_project(bumped)[2], NEXT)

    def test_disagreeing_debug_and_release_versions_stop_the_bump(self):
        project = PROJECT.replace(b"MARKETING_VERSION = 1.0.1;", b"MARKETING_VERSION = 1.0.2;", 1)
        with self.assertRaisesRegex(version.ProjectError, "matching Debug and Release"):
            version.bumped_project(project, CURRENT, NEXT)

    def test_next_patch_supports_missing_components(self):
        for current, target in (("1", "1.0.1"), ("1.0", "1.0.1"), ("1.0.9", "1.0.10")):
            with self.subTest(current=current):
                self.assertEqual(version.next_patch(current), target)


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / "build/ci"
        scratch.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix="app-store-version-", dir=scratch)
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name) / "output"
        environment = patch.dict(os.environ, {
            "RUNNER_TEMP": temporary.name, "GITHUB_OUTPUT": str(self.output),
            "ASC_KEY_ID": "FIXTURE", "ASC_ISSUER_ID": "fake-issuer",
        })
        self.addCleanup(environment.stop)
        environment.start()
        for mock in (patch.object(testflight.AppStore, "token", return_value="apple-read"),
                     patch.object(testflight, "urlopen", side_effect=self.fake_connection),
                     redirect_stdout(io.StringIO())):
            self.enterContext(mock)
        self.read_repo = version.Repository("github-read")
        self.write_repo = version.Repository("github-read", "app-write")
        self.calls = []
        self.gets = {
            "/v1/apps": listing({"id": "preview", "attributes": {"bundleId": version.APP + ".preview"}},
                                {"id": "ledger", "attributes": {"bundleId": version.APP}}),
            APP_VERSIONS: listing(app_version("PENDING_DEVELOPER_RELEASE")),
            (f"contents/{version.PROJECT_FILE}", "main"): content_file(PROJECT),
            (f"contents/{version.PROJECT_FILE}", MAIN): content_file(PROJECT),
            "git/ref/heads/main": {"object": {"sha": MAIN}}, "pulls": [],
            f"git/matching-refs/heads/{BRANCH}": [], f"git/commits/{MAIN}": {"tree": {"sha": "base-tree"}},
        }
        self.posts = {"git/trees": {"sha": "bump-tree"}, "git/commits": {"sha": BRANCH_HEAD},
                      "git/refs": {"ref": f"refs/heads/{BRANCH}"}, "pulls": {"number": 61}}

    def fake_connection(self, request, timeout):
        url = urlsplit(request.full_url)
        query = parse_qs(url.query)
        method = request.get_method()
        path = url.path.removeprefix(f"/repos/{version.REPOSITORY}/")
        self.calls.append((method, path, query, json.loads(request.data) if request.data else None))
        if url.hostname == "api.appstoreconnect.apple.com":
            self.assertEqual(method, "GET")
            token = "apple-read"
        else:
            self.assertEqual(url.hostname, "api.github.com")
            token = "github-read" if method == "GET" else "app-write"
        self.assertEqual(request.get_header("Authorization"), f"Bearer {token}")
        if method == "GET":
            key = (path, query["ref"][0]) if "ref" in query else path
            response = self.gets[key]
        else:
            self.assertEqual(method, "POST")
            response = self.posts[path]
        if isinstance(response, int):
            raise HTTPError(request.full_url, response, "private-response-body", None, None)
        return io.BytesIO(json.dumps(response).encode())

    def check(self):
        with patch.dict(os.environ, {"ASC_PRIVATE_KEY": "fake-key"}):
            version.check(self.read_repo)
        return self.output.read_text() if self.output.exists() else ""

    def writes(self):
        return [(path, payload) for method, path, _, payload in self.calls if method == "POST"]

    def test_approval_opens_patch_only_pr_from_current_main(self):
        self.assertEqual(self.check(), f"approved={CURRENT}\n")
        self.assertEqual(self.writes(), [])
        self.assertIn(("GET", "/v1/apps", {"filter[bundleId]": [version.APP]}, None), self.calls)
        self.assertIn(("GET", APP_VERSIONS, {"filter[platform]": ["IOS"], "filter[versionString]": [CURRENT]}, None),
                      self.calls)
        version.propose(self.write_repo, CURRENT)
        writes = self.writes()
        self.assertEqual([path for path, _ in writes], ["git/trees", "git/commits", "git/refs", "pulls"])
        self.assertEqual(writes[0][1], {"base_tree": "base-tree", "tree": [{
            "path": version.PROJECT_FILE, "mode": "100644", "type": "blob", "content": UPDATED.decode(),
        }]})
        self.assertEqual(writes[1][1]["parents"], [MAIN])
        self.assertEqual(writes[2][1], {"sha": BRANCH_HEAD, "ref": f"refs/heads/{BRANCH}"})
        self.assertEqual(writes[3][1]["head"], BRANCH)
        self.assertEqual(writes[3][1]["base"], "main")

    def test_released_states_on_current_or_legacy_attribute_are_approved(self):
        for row in (app_version("READY_FOR_DISTRIBUTION"),
                    app_version("READY_FOR_SALE", attribute="appStoreState")):
            with self.subTest(row=row):
                self.output.unlink(missing_ok=True)
                self.gets[APP_VERSIONS] = listing(row)
                self.assertEqual(self.check(), f"approved={CURRENT}\n")

    def test_pending_missing_higher_or_other_platform_never_qualify(self):
        higher = app_version("READY_FOR_DISTRIBUTION", number=NEXT)
        mac = app_version("READY_FOR_DISTRIBUTION", platform="MAC_OS")
        for rows in ((), (higher,), (mac,), (app_version("WAITING_FOR_REVIEW"), higher),
                     ({"attributes": {**app_version("IN_REVIEW")["attributes"],
                                      "appStoreState": "READY_FOR_SALE"}},),
                     (app_version("PREPARE_FOR_SUBMISSION"),)):
            with self.subTest(rows=rows):
                self.gets[APP_VERSIONS] = listing(*rows)
                self.assertEqual(self.check(), "")
                self.assertEqual(self.writes(), [])

    def test_already_bumped_main_never_reuses_prior_approval(self):
        self.gets[(f"contents/{version.PROJECT_FILE}", "main")] = content_file(UPDATED)
        self.gets[(f"contents/{version.PROJECT_FILE}", MAIN)] = content_file(UPDATED)
        self.assertEqual(self.check(), "")
        version.propose(self.write_repo, CURRENT)
        self.assertEqual(self.writes(), [])

    def test_manually_named_pr_with_equivalent_version_prevents_a_new_pr(self):
        self.gets["pulls"] = [{"head": {"label": "luisaugusto:manual-patch", "sha": BRANCH_HEAD}, "number": 59}]
        self.gets[(f"contents/{version.PROJECT_FILE}", BRANCH_HEAD)] = content_file(UPDATED)
        self.assertEqual(self.check(), "")
        version.propose(self.write_repo, CURRENT)
        self.assertEqual(self.writes(), [])

    def test_repeat_with_automation_pr_open_writes_nothing(self):
        self.gets["pulls"] = [{"head": {"label": f"{version.REPOSITORY.split('/')[0]}:{BRANCH}", "sha": BRANCH_HEAD}, "number": 61}]
        self.assertEqual(self.check(), "")
        version.propose(self.write_repo, CURRENT)
        self.assertEqual(self.writes(), [])

    def test_main_advancing_during_pr_discovery_prevents_writes(self):
        with patch.object(self.write_repo, "main_tip", side_effect=[MAIN, "c" * 40]):
            version.propose(self.write_repo, CURRENT)
        self.assertEqual(self.writes(), [])

    def test_retry_reuses_branch_when_only_the_expected_bump_is_present(self):
        self.posts["pulls"] = 503
        with self.assertRaisesRegex(version.WorkflowError, r"GitHub API call to pulls failed \(HTTP 503\)"):
            version.propose(self.write_repo, CURRENT)
        self.calls.clear()
        self.posts["pulls"] = {"number": 61}
        self.gets[f"git/matching-refs/heads/{BRANCH}"] = [
            {"ref": f"refs/heads/{BRANCH}", "object": {"sha": BRANCH_HEAD}},
        ]
        self.gets[f"compare/{MAIN}...{BRANCH_HEAD}"] = {
            "merge_base_commit": {"sha": MAIN}, "ahead_by": 1,
            "files": [{"filename": version.PROJECT_FILE, "status": "modified"}],
        }
        self.gets[(f"contents/{version.PROJECT_FILE}", BRANCH_HEAD)] = content_file(UPDATED)
        version.propose(self.write_repo, CURRENT)
        self.assertEqual([path for path, _ in self.writes()], ["pulls"])

        self.calls.clear()
        self.gets[(f"contents/{version.PROJECT_FILE}", BRANCH_HEAD)] = content_file(PROJECT)
        with self.assertRaisesRegex(version.WorkflowError, "does not contain the expected patch bump"):
            version.propose(self.write_repo, CURRENT)
        self.assertEqual(self.writes(), [])

    def test_apple_api_failure_is_reported_and_produces_no_pr(self):
        self.gets[APP_VERSIONS] = 503
        with self.assertRaisesRegex(version.WorkflowError, r"App Store Connect version lookup failed \(HTTP 503\)"):
            self.check()
        self.assertFalse(self.output.exists())
        self.assertEqual(self.writes(), [])

    def test_github_api_failure_in_duplicate_check_prevents_writes(self):
        self.gets["pulls"] = 403
        with self.assertRaisesRegex(version.WorkflowError, r"GitHub API call to pulls failed \(HTTP 403\)"):
            self.check()
        with self.assertRaisesRegex(version.WorkflowError, "GitHub API call to pulls failed"):
            version.propose(self.write_repo, CURRENT)
        self.assertFalse(self.output.exists())
        self.assertEqual(self.writes(), [])


if __name__ == "__main__":
    unittest.main()
