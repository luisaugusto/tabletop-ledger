"""Plan production TestFlight and App Store candidate uploads."""

import base64
from datetime import datetime, timedelta, timezone
import io
from itertools import count
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen
import zipfile
from zoneinfo import ZoneInfo

from testflight_inputs import APP, EXPORT_OPTIONS, SCHEME, archive_arguments, command, fingerprint


ASC = "https://api.appstoreconnect.apple.com"
GITHUB = "https://api.github.com"
INTENT = "testflight-intent.json"
PROVENANCE = "Shipping inputs SHA-256 "
RELEASE_WORKFLOW = ".github/workflows/monday-release.yml"
EDITABLE_VERSION_STATES = {
    "PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW", "DEVELOPER_REJECTED",
    "REJECTED", "METADATA_REJECTED", "INVALID_BINARY",
}
MARKETING_VERSION = re.compile(r"[0-9]+(\.[0-9]+){0,2}")


def request(url, token, payload=None, method=None):
    body = json.dumps(payload).encode() if payload is not None else None
    req = Request(url, data=body, method=method, headers={"Content-Type": "application/json"})
    # The GitHub artifact endpoint redirects to a temporary download URL.
    req.add_unredirected_header("Authorization", f"Bearer {token}")
    try:
        with urlopen(req, timeout=30) as response:
            return response.read()
    except HTTPError as error:
        raise RuntimeError(f"{req.get_method()} {url.split('?')[0]} returned HTTP {error.code}.") from None


def b64(value):
    return base64.urlsafe_b64encode(value).decode().rstrip("=")


def es256_signature(der):
    # OpenSSL emits an ASN.1 sequence of two integers. JWT requires fixed-width R and S.
    if len(der) < 8 or der[0] != 0x30 or der[1] != len(der) - 2:
        raise ValueError("Unexpected ECDSA signature format.")
    parts = []
    offset = 2
    for _ in range(2):
        tag, length = der[offset:offset + 2]
        offset += 2
        if tag != 2 or not 1 <= length <= 33 or offset + length > len(der):
            raise ValueError("Unexpected ECDSA signature integer.")
        parts.append(int.from_bytes(der[offset:offset + length], "big").to_bytes(32, "big"))
        offset += length
    if offset != len(der):
        raise ValueError("Unexpected ECDSA signature length.")
    return b"".join(parts)


class AppStore:
    def __init__(self, private_key, key_id, issuer):
        self.key = private_key
        self.header = b64(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
        self.issuer = issuer
        # The API's bundle filter can also return apps with suffixed IDs
        # (such as Ledger Preview). Never choose one of those for production.
        apps = [app for app in self.list("apps", {"filter[bundleId]": APP})
                if app["attributes"]["bundleId"] == APP]
        if len(apps) != 1:
            raise ValueError(f"Expected exactly one App Store Connect app with bundle ID {APP}; found {len(apps)}.")
        self.app = apps[0]["id"]

    def token(self):
        now = int(time.time())
        claims = b64(json.dumps({"iss": self.issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}).encode())
        message = f"{self.header}.{claims}"
        der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(self.key)],
                             input=message.encode(), stdout=subprocess.PIPE, check=True).stdout
        return f"{message}.{b64(es256_signature(der))}"

    def list(self, path, params=None):
        url = f"{ASC}/v1/{path}?{urlencode(params or {})}"
        while url:
            if not url.startswith(f"{ASC}/v1/"):
                raise ValueError("Invalid App Store Connect pagination link.")
            response = json.loads(request(url, self.token()))
            yield from response["data"]
            url = response["links"].get("next")

    def builds(self, number=None):
        filters = {"filter[app]": self.app, "sort": "-uploadedDate", "limit": 200}
        if number is not None:
            filters["filter[version]"] = number
        return list(self.list("builds", filters))

    def matches_version(self, build, version):
        prerelease = build["relationships"]["preReleaseVersion"]["links"]["related"]
        if not prerelease.startswith(f"{ASC}/v1/"):
            raise ValueError("Invalid App Store Connect prerelease version link.")
        attributes = json.loads(request(prerelease, self.token()))["data"]["attributes"]
        return attributes["version"] == version and attributes["platform"] == "IOS"

    def distribution_link(self):
        return f"[App Store Connect](https://appstoreconnect.apple.com/apps/{self.app}/distribution)"

    def require_editable_version(self, version):
        if not MARKETING_VERSION.fullmatch(version):
            raise ValueError(f"Correct MARKETING_VERSION ({version!r}) on main before preparing a release candidate.")
        versions = self.list(f"apps/{self.app}/appStoreVersions", {
            "filter[platform]": "IOS", "filter[versionString]": version,
        })
        states = []
        for item in versions:
            attributes = item["attributes"]
            if attributes["versionString"] == version and attributes["platform"] == "IOS":
                states.append(attributes.get("appVersionState") or attributes.get("appStoreState"))
        if len(states) != 1 or states[0] not in EDITABLE_VERSION_STATES:
            state = states[0] if len(states) == 1 else "no unique matching iOS version"
            raise ValueError(f"App Store version {version} is unavailable for build selection ({state}). "
                             f"Open an editable iOS version for {version} in {self.distribution_link()}, "
                             "or update MARKETING_VERSION on main if a new version is needed.")

    def notes(self, build):
        return next((note for note in self.list(f"builds/{build['id']}/betaBuildLocalizations")
                     if note["attributes"]["locale"] == "en-US"), None)

    def write(self, path, data, method="POST"):
        request(f"{ASC}/v1/{path}", self.token(), {"data": data}, method=method)

    def internal_group(self, group_id):
        group = next((group for group in self.list(f"apps/{self.app}/betaGroups")
                      if group["id"] == group_id), None)
        if not group or not group["attributes"]["isInternalGroup"]:
            raise ValueError(f"Choose an internal beta group for {APP}.")
        return group

    def assign_internal_group(self, build, group_id):
        group = self.internal_group(group_id)
        if build["attributes"].get("usesNonExemptEncryption") is not False:
            raise ValueError(f"App Store Connect has not confirmed the expected export compliance declaration for "
                             f"{APP} build {build['attributes']['version']}. Check Export Compliance for this build and rerun.")
        if not group["attributes"].get("hasAccessToAllBuilds") and not any(
            linked["id"] == build["id"] for linked in self.list(f"betaGroups/{group_id}/builds")
        ):
            self.write(f"betaGroups/{group_id}/relationships/builds", [{"type": "builds", "id": build["id"]}])

    def distribute(self, build, intent, group_id):
        self.assign_internal_group(build, group_id)
        notes = self.notes(build)
        # Keep any existing tester instructions in this localization.
        whats_new = f"Source commit {intent['sha']}\n{PROVENANCE}{intent['fingerprint']}"
        data = {"type": "betaBuildLocalizations", "attributes": {"whatsNew": whats_new}}
        if notes:
            existing = notes["attributes"].get("whatsNew") or ""
            if whats_new in existing:
                return
            if existing:
                data["attributes"]["whatsNew"] = f"{existing}\n\n{whats_new}"
            self.write(f"betaBuildLocalizations/{notes['id']}", dict(data, id=notes["id"]), method="PATCH")
        else:
            data["attributes"]["locale"] = "en-US"
            data["relationships"] = {"build": {"data": {"type": "builds", "id": build["id"]}}}
            self.write("betaBuildLocalizations", data)


class Intents:
    def __init__(self, repository, repository_id, token):
        self.repo_url = f"{GITHUB}/repos/{repository}"
        self.repo_id = int(repository_id)
        self.token = token

    def json(self, path, **params):
        query = f"?{urlencode(params)}" if params else ""
        return json.loads(request(f"{self.repo_url}/{path}{query}", self.token))

    def rows(self, path, key, **params):
        for page in count(1):
            rows = self.json(path, per_page=100, page=page, **params)[key]
            yield from rows
            if len(rows) < 100:
                return

    def read(self, artifact, number):
        archive = request(f"{self.repo_url}/actions/artifacts/{artifact['id']}/zip", self.token)
        with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
            if bundle.getinfo(INTENT).file_size > 4096:
                raise ValueError("Invalid TestFlight intent artifact.")
            intent = json.loads(bundle.read(INTENT))
        if (intent["build"] != number or intent["bundle"] != APP
                or not re.fullmatch(r"[0-9a-f]{40}", intent["sha"])
                or not re.fullmatch(r"[0-9a-f]{64}", intent["fingerprint"])
                or not MARKETING_VERSION.fullmatch(intent["version"])):
            raise ValueError("TestFlight intent artifact has invalid provenance.")
        return intent

    def get(self, number, *, receipt=False):
        name = receipt_name(number) if receipt else artifact_name(number)
        results = self.json("actions/artifacts", name=name, per_page=100)
        intents = []
        for artifact in results["artifacts"]:
            run = artifact.get("workflow_run") or {}
            if artifact["expired"] or run.get("head_branch") != "main" or any(
                run.get(name) != self.repo_id for name in ("repository_id", "head_repository_id")
            ):
                continue
            run = self.json(f"actions/runs/{run['id']}")
            if run["event"] not in ("schedule", "workflow_dispatch"):
                continue
            intent = self.read(artifact, number)
            if (receipt or "week" in intent) and run.get("path", "").partition("@")[0] != RELEASE_WORKFLOW:
                continue
            intents.append(intent)
        if results["total_count"] > len(results["artifacts"]) or len(intents) > 1:
            raise ValueError(f"Ambiguous TestFlight intent for build {number}.")
        return intents[0] if intents else None

    def weekly(self, monday):
        # Look up the same reservation by week and by build number without a second reservation artifact.
        start = monday.astimezone(timezone.utc)
        end = (monday + timedelta(days=7)).astimezone(timezone.utc) - timedelta(seconds=1)
        created = f"{start:%Y-%m-%dT%H:%M:%SZ}..{end:%Y-%m-%dT%H:%M:%SZ}"
        workflow = RELEASE_WORKFLOW.rsplit("/", 1)[1]
        intents = []
        for run in self.rows(f"actions/workflows/{workflow}/runs", "workflow_runs", branch="main", created=created):
            if (run["event"] not in ("schedule", "workflow_dispatch") or run["head_branch"] != "main"
                    or (run.get("head_repository") or {}).get("id") != self.repo_id
                    or run["repository"]["id"] != self.repo_id):
                continue
            for artifact in self.rows(f"actions/runs/{run['id']}/artifacts", "artifacts"):
                match = re.fullmatch(r"testflight-intent-([0-9]{1,4})", artifact["name"])
                if not match:
                    continue
                if artifact["expired"]:
                    raise ValueError("The weekly reservation expired. Review App Store Connect before retrying delivery.")
                intent = self.read(artifact, match[1])
                if intent.get("week") != monday.date().isoformat():
                    raise ValueError("The weekly reservation does not match its run's Pacific week.")
                intents.append(intent)
        if len(intents) > 1:
            raise ValueError(f"Multiple release candidates are reserved for the week of {monday.date()}.")
        return intents[0] if intents else None


def artifact_name(number):
    return f"testflight-intent-{number}"


def receipt_name(number):
    return f"testflight-uploaded-{number}"


def pacific_monday(created_at):
    created = datetime.fromisoformat(created_at.replace("Z", "+00:00"))
    local = created.astimezone(ZoneInfo("America/Los_Angeles"))
    return (local - timedelta(days=local.weekday())).replace(hour=0, minute=0, second=0, microsecond=0)


def build_day(build):
    return datetime.fromisoformat(build["attributes"]["uploadedDate"].replace("Z", "+00:00")).astimezone(timezone.utc).date().isoformat()


def checkpoint(notes):
    whats_new = (notes["attributes"].get("whatsNew") or "") if notes else ""
    matches = re.findall(rf"^{re.escape(PROVENANCE)}([0-9a-f]{{64}})$", whats_new, re.MULTILINE)
    return matches[-1] if matches else None


def matching_build(store, intent):
    builds = store.builds(intent["build"])
    matches = [build for build in builds if store.matches_version(build, intent["version"])]
    if len(matches) > 1:
        raise ValueError(f"App Store Connect returned multiple matches for build {intent['build']}.")
    if "week" in intent and builds and not matches:
        raise ValueError(f"Build number {intent['build']} belongs to a different version or platform in App Store Connect. "
                         "Review the reserved number before retrying the release candidate.")
    return matches[0] if matches else None


def wait_for_build(store, intent, timeout):
    deadline = time.monotonic() + timeout
    while True:
        build = matching_build(store, intent)
        if build:
            state = build["attributes"]["processingState"]
            if state == "VALID":
                return build
            if state != "PROCESSING":
                raise ValueError(f"Apple reported {state} for build {intent['build']}. Check the processing errors in App Store Connect.")
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Apple has not confirmed processing of build {intent['build']}. Check its TestFlight status and rerun.")
        time.sleep(30)


def publish(store, intent, group, timeout=25 * 60):
    build = wait_for_build(store, intent, timeout)
    store.distribute(build, intent, group)
    return build


def confirm_release(store, intent, timeout=25 * 60):
    build = wait_for_build(store, intent, timeout)
    attributes = build["attributes"]
    if attributes.get("usesNonExemptEncryption") is not False:
        raise ValueError(f"Build {intent['build']} processed. Resolve its Export Compliance in App Store Connect and rerun.")
    if attributes.get("expired") is not False or attributes.get("buildAudienceType") == "INTERNAL_ONLY":
        raise ValueError(f"Build {intent['build']} processed but is unavailable for App Store selection. Inspect it in App Store Connect.")
    store.require_editable_version(intent["version"])
    return build


def choose_upload(store, intents, current, group, scheduled, today):
    builds = store.builds()
    # A failed or cancelled Actions run can leave a build processing at Apple.
    # Reconcile it before comparing to the latest successful upload.
    for build in builds:
        attributes = build["attributes"]
        state = attributes["processingState"]
        if state not in ("VALID", "PROCESSING"):
            continue
        digest = checkpoint(store.notes(build)) if state == "VALID" else None
        if digest == current["fingerprint"]:
            store.assign_internal_group(build, group)
            return "unchanged", None, build
        if digest is None:
            intent = intents.get(attributes["version"])
            if intent and store.matches_version(build, intent["version"]):
                build = publish(store, intent, group)
                if intent["fingerprint"] == current["fingerprint"]:
                    return "unchanged", None, build
            elif state == "PROCESSING":
                continue
        break

    if scheduled and any(build_day(build) == today for build in builds):
        return "daily-limit", None, None

    decision, intent = reserve_build(builds, intents, current, today, scheduled=scheduled)
    return decision, intent, None


def reserve_build(builds, intents, current, today, *, scheduled=False, week=None):
    # Use a monotonically increasing integer above the leading component of
    # every existing production build number, including rejected builds.
    used = [int(build["attributes"]["version"].split(".")[0]) for build in builds]
    for number in range(max([current["minimum"], *used]) + 1, 10000):
        intent = intents.get(str(number))
        if not intent:
            intent = dict(current, build=str(number), reserved=today)
            if week:
                intent["week"] = week
            return "new", intent
        if not week and "week" not in intent and (
            intent["fingerprint"], intent["version"]
        ) == (current["fingerprint"], current["version"]):
            return "retry", intent
        if scheduled and intent["reserved"] == today:
            return "daily-limit", None
    raise ValueError("No greater four-digit production build number is available.")


def report(message, build=None):
    print(message)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(message, file=summary)
    if build:
        output(build_id=build["id"], build_number=build["attributes"]["version"])


def output(**fields):
    with open(os.environ["GITHUB_OUTPUT"], "a") as file:
        for name, value in fields.items():
            print(f"{name}={value}", file=file)


def archive_inputs(sha):
    root = Path.cwd()
    tracked = command("git", "ls-files", "-z").rstrip("\0").split("\0")
    toolchain = [command("xcodebuild", "-version"), command("xcrun", "--sdk", "iphoneos", "--show-sdk-build-version")]
    digest, configuration = fingerprint(root, tracked, toolchain, os.environ["APPLE_TEAM_ID"])
    settings = json.loads(command("xcodebuild", *archive_arguments(configuration), "-showBuildSettings", "-json"))
    app_settings = next(entry["buildSettings"] for entry in settings if entry["target"] == SCHEME)
    if app_settings["PRODUCT_BUNDLE_IDENTIFIER"] != APP:
        raise ValueError(f"The production archive must use bundle {APP}.")
    return {"bundle": APP, "fingerprint": digest, "sha": sha, "version": app_settings["MARKETING_VERSION"],
            "configuration": configuration, "minimum": int(app_settings["CURRENT_PROJECT_VERSION"].split(".")[0])}


def save_plan(path, intent, sha, decision):
    try:
        subprocess.run(["git", "merge-base", "--is-ancestor", intent["sha"], sha], check=True)
    except subprocess.CalledProcessError:
        raise ValueError("The reserved archive commit is no longer reachable from trusted main.") from None
    path.write_text(json.dumps(intent) + "\n")
    output(upload=str(decision != "confirm").lower(), reserve=str(decision == "new").lower(),
           artifact=artifact_name(intent["build"]), source=intent["sha"])


def plan(store, path, group, intents):
    current = archive_inputs(command("git", "rev-parse", "HEAD"))
    decision, intent, build = choose_upload(store, intents, current, group, os.environ["GITHUB_EVENT_NAME"] == "schedule",
                                            datetime.now(timezone.utc).date().isoformat())
    if decision == "unchanged":
        report(f"Skipped archive and upload. Production build {build['attributes']['version']} has identical shipping inputs. "
               "The configured internal TestFlight group has access.", build)
    elif decision == "daily-limit":
        report("Skipped archive and upload. Today's UTC production upload slot has been used or reserved.")
    else:
        store.internal_group(group)
        save_plan(path, intent, current["sha"], decision)
        report(f"Planned {APP} {intent['version']} ({intent['build']}) from main commit `{intent['sha']}`. "
               f"Shipping inputs SHA-256 `{intent['fingerprint']}`.")


def report_release(store, intent, status, build=None):
    report(f"{status}. {APP} {intent['version']} ({intent['build']}) from main commit `{intent['sha']}` "
           f"for the Pacific week of {intent['week']}. {store.distribution_link()}", build)


def plan_release(store, path, intents):
    run = intents.json(f"actions/runs/{os.environ['GITHUB_RUN_ID']}")
    if run["path"].partition("@")[0] != RELEASE_WORKFLOW:
        raise ValueError("Run release candidate delivery from the Monday App Store release candidate workflow on main.")
    monday = pacific_monday(run["created_at"])
    sha = command("git", "rev-parse", "HEAD")
    intent = intents.weekly(monday)
    if intent:
        build = matching_build(store, intent)
        receipt = intents.get(intent["build"], receipt=True) if not build else None
        if receipt and receipt != intent:
            raise ValueError("The release candidate upload receipt does not match the reserved build.")
        if build or receipt:
            save_plan(path, intent, sha, "confirm")
            output(confirm="true")
            report_release(store, intent, "Already uploaded. Checking processing and App Store availability")
            return
        store.require_editable_version(intent["version"])
        decision = "retry"
    else:
        current = archive_inputs(sha)
        store.require_editable_version(current["version"])
        today = datetime.now(timezone.utc).date().isoformat()
        decision, intent = reserve_build(store.builds(), intents, current, today, week=monday.date().isoformat())
    save_plan(path, intent, sha, decision)
    output(receipt=receipt_name(intent["build"]))
    report_release(store, intent, "Planned release candidate")


def run_archive_command(args, handoff):
    try:
        subprocess.run(args, check=True)
    except subprocess.CalledProcessError:
        raise ValueError(handoff) from None


def verify_archive_sdk(executable):
    build_versions = command("xcrun", "vtool", "-show-build", str(executable))
    platforms = re.findall(r"^[ \t]*platform[ \t]+(\S+)[ \t]*$", build_versions, re.MULTILINE)
    sdks = re.findall(r"^[ \t]*sdk[ \t]+(\S+)[ \t]*$", build_versions, re.MULTILINE)
    if not sdks or platforms != ["IOS"] * len(sdks) or any(
        not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", sdk) or int(sdk.split(".", 1)[0]) < 27
        for sdk in sdks
    ):
        raise ValueError(f"The production archive must use the iOS 27 SDK or later.\n{build_versions}")
    print(f"Verified iOS SDK {', '.join(sdks)} in the production archive.")


def archive_and_upload(intent, key, scratch):
    if command("git", "rev-parse", "HEAD") != intent["sha"]:
        raise ValueError("The checkout does not match the reserved production archive commit.")
    team = os.environ["APPLE_TEAM_ID"]
    profile = os.environ["TESTFLIGHT_PROFILE_UUID"]
    archive = scratch / "GameJournal.xcarchive"
    run_archive_command([
        "xcodebuild", *archive_arguments(intent["configuration"]),
        "-archivePath", str(archive), "-derivedDataPath", str(scratch / "DerivedData"),
        f"DEVELOPMENT_TEAM={team}", f"CODE_SIGN_STYLE={EXPORT_OPTIONS['signingStyle'].title()}",
        f"CODE_SIGN_IDENTITY={EXPORT_OPTIONS['signingCertificate']}",
        f"PROVISIONING_PROFILE_SPECIFIER={profile}", f"CURRENT_PROJECT_VERSION={intent['build']}", "archive",
    ], "Production archive failed. Check the Xcode diagnostics and verify production signing before rerunning.")
    app_path = archive / "Products/Applications/GameJournal.app"
    with (app_path / "Info.plist").open("rb") as file:
        app = plistlib.load(file)
    if (app["CFBundleIdentifier"], app["CFBundleShortVersionString"], app["CFBundleVersion"]) != (
        APP, intent["version"], intent["build"]
    ):
        raise ValueError("The archive's bundle, version, or build number does not match the production plan.")
    if app.get("ITSAppUsesNonExemptEncryption") is not False:
        raise ValueError("The production archive must contain ITSAppUsesNonExemptEncryption as Boolean false.")
    verify_archive_sdk(app_path / app["CFBundleExecutable"])
    run_archive_command(["codesign", "--verify", "--deep", "--strict", str(app_path)],
                        "The production archive signature failed validation. Verify production signing before rerunning.")
    options = scratch / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(dict(EXPORT_OPTIONS, teamID=team, provisioningProfiles={APP: profile})))
    run_archive_command([
        "xcodebuild", "-exportArchive", "-archivePath", str(archive), "-exportPath", str(scratch / "export"),
        "-exportOptionsPlist", str(options), "-allowProvisioningUpdates", "-authenticationKeyPath", str(key),
        "-authenticationKeyID", os.environ["ASC_KEY_ID"], "-authenticationKeyIssuerID", os.environ["ASC_ISSUER_ID"],
    ], "Xcode did not confirm the upload. Check its validation diagnostics and the reserved build in App Store Connect before rerunning.")


def main():
    mode = sys.argv[1]
    if mode not in ("plan", "archive", "publish") or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise ValueError("The TestFlight upload runs on a GitHub-hosted runner.")
    runner_temp = Path(os.environ["RUNNER_TEMP"])
    path = runner_temp / INTENT
    release = os.environ.get("TESTFLIGHT_RELEASE_CANDIDATE") == "true"
    group = os.environ.get("ASC_INTERNAL_GROUP_ID")
    if not release and not group:
        raise ValueError("Set ASC_INTERNAL_GROUP_ID in the production environment.")
    if not os.environ.get("APPLE_TEAM_ID"):
        raise ValueError("Set APPLE_TEAM_ID in the testflight-production environment.")
    with tempfile.TemporaryDirectory(prefix="testflight-key-", dir=runner_temp) as scratch:
        key_id = os.environ.get("ASC_KEY_ID", "")
        issuer = os.environ.get("ASC_ISSUER_ID")
        contents = os.environ.pop("ASC_PRIVATE_KEY", "")
        if not re.fullmatch(r"[A-Z0-9]+", key_id) or not issuer or not contents:
            raise ValueError("Configure the App Store Connect team API key in the testflight-production environment.")
        key = Path(scratch) / f"AuthKey_{key_id}.p8"
        key.write_text(contents)
        key.chmod(0o600)
        if mode == "archive":
            intent = json.loads(path.read_text())
            archive_and_upload(intent, key, Path(scratch))
            if release:
                report(f"Uploaded {APP} {intent['version']} ({intent['build']}). Apple processing and App Store selection are pending verification.")
            return
        store = AppStore(key, key_id, issuer)
        if mode == "plan":
            intents = Intents(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_REPOSITORY_ID"], os.environ["GH_TOKEN"])
            if release:
                plan_release(store, path, intents)
            else:
                plan(store, path, group, intents)
            return
        intent = json.loads(path.read_text())
        if release:
            build = confirm_release(store, intent)
            report_release(store, intent, "Ready to select in the matching iOS App Store version", build)
            return
        build = publish(store, intent, group)
        report(f"Apple processed {APP} {intent['version']} ({intent['build']}) as VALID. "
               f"The build is assigned to the internal TestFlight group. App Store Connect build ID `{build['id']}`.", build)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} exited with status {error.returncode}.")
    except (KeyError, ValueError, RuntimeError, TimeoutError, zipfile.BadZipFile) as error:
        if os.environ.get("TESTFLIGHT_RELEASE_CANDIDATE") == "true" and os.environ.get("GITHUB_STEP_SUMMARY"):
            report(f"Release candidate stopped. {error}")
        sys.exit(str(error))
