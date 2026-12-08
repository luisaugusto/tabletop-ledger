"""Plan a production TestFlight upload and record its provenance after processing."""

import base64
from datetime import datetime, timezone
import io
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

from testflight_inputs import APP, EXPORT_OPTIONS, SCHEME, archive_arguments, command, fingerprint


ASC = "https://api.appstoreconnect.apple.com"
GITHUB = "https://api.github.com"
INTENT = "testflight-intent.json"
PROVENANCE = "Shipping inputs SHA-256 "


def request(url, token, payload=None, method=None):
    body = json.dumps(payload).encode() if payload is not None else None
    req = Request(url, data=body, method=method, headers={"Content-Type": "application/json"})
    # The GitHub artifact endpoint redirects to a temporary download URL.
    req.add_unredirected_header("Authorization", f"Bearer {token}")
    try:
        with urlopen(req, timeout=30) as response:
            return response.read()
    except HTTPError as error:
        raise RuntimeError(f"{req.method} {url.split('?')[0]} returned HTTP {error.code}.") from None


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
        apps = list(self.list("apps", {"filter[bundleId]": APP}))
        if len(apps) != 1 or apps[0]["attributes"]["bundleId"] != APP:
            raise ValueError(f"App Store Connect must contain exactly one app for {APP}.")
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

    def get(self, number):
        path = f"{self.repo_url}/actions/artifacts?{urlencode({'name': artifact_name(number), 'per_page': 100})}"
        results = json.loads(request(path, self.token))
        intents = []
        for artifact in results["artifacts"]:
            run = artifact.get("workflow_run") or {}
            if artifact["expired"] or run.get("head_branch") != "main" or any(
                run.get(name) != self.repo_id for name in ("repository_id", "head_repository_id")
            ):
                continue
            run = json.loads(request(f"{self.repo_url}/actions/runs/{run['id']}", self.token))
            if run["event"] not in ("schedule", "workflow_dispatch"):
                continue
            archive = request(f"{self.repo_url}/actions/artifacts/{artifact['id']}/zip", self.token)
            with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
                if bundle.getinfo(INTENT).file_size > 4096:
                    raise ValueError("Invalid TestFlight intent artifact.")
                intent = json.loads(bundle.read(INTENT))
            if (intent["build"] != number or intent["bundle"] != APP
                    or not re.fullmatch(r"[0-9a-f]{40}", intent["sha"])
                    or not re.fullmatch(r"[0-9a-f]{64}", intent["fingerprint"])
                    or not re.fullmatch(r"\d+(\.\d+){0,2}", intent["version"])):
                raise ValueError("TestFlight intent artifact has invalid provenance.")
            intents.append(intent)
        if results["total_count"] > len(results["artifacts"]) or len(intents) > 1:
            raise ValueError(f"Ambiguous TestFlight intent for build {number}.")
        return intents[0] if intents else None


def artifact_name(number):
    return f"testflight-intent-{number}"


def build_day(build):
    return datetime.fromisoformat(build["attributes"]["uploadedDate"].replace("Z", "+00:00")).astimezone(timezone.utc).date().isoformat()


def checkpoint(notes):
    whats_new = (notes["attributes"].get("whatsNew") or "") if notes else ""
    matches = re.findall(rf"^{re.escape(PROVENANCE)}([0-9a-f]{{64}})$", whats_new, re.MULTILINE)
    return matches[-1] if matches else None


def publish(store, intent, group, timeout=25 * 60):
    deadline = time.monotonic() + timeout
    while True:
        builds = [build for build in store.builds(intent["build"]) if store.matches_version(build, intent["version"])]
        if len(builds) > 1:
            raise ValueError(f"App Store Connect returned multiple matches for build {intent['build']}.")
        if builds:
            build = builds[0]
            state = build["attributes"]["processingState"]
            if state == "VALID":
                store.distribute(build, intent, group)
                return build
            if state != "PROCESSING":
                raise ValueError(f"Apple reported {state} for build {intent['build']}.")
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Apple has not confirmed processing of build {intent['build']}. Check its TestFlight status and rerun.")
        time.sleep(30)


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

    # Use a monotonically increasing integer above the leading component of
    # every existing production build number, including rejected builds.
    used = [int(build["attributes"]["version"].split(".")[0]) for build in builds]
    number = max([current["minimum"], *used]) + 1
    while number <= 9999:
        intent = intents.get(str(number))
        if not intent:
            return "new", dict(current, build=str(number), reserved=today), None
        if intent["fingerprint"] == current["fingerprint"] and intent["version"] == current["version"]:
            return "retry", intent, None
        if scheduled and intent["reserved"] == today:
            return "daily-limit", None, None
        number += 1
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


def plan(store, path, group):
    root = Path.cwd()
    tracked = command("git", "ls-files", "-z").rstrip("\0").split("\0")
    toolchain = [command("xcodebuild", "-version"), command("xcrun", "--sdk", "iphoneos", "--show-sdk-build-version")]
    digest, configuration = fingerprint(root, tracked, toolchain, os.environ["APPLE_TEAM_ID"])
    settings = json.loads(command("xcodebuild", *archive_arguments(configuration), "-showBuildSettings", "-json"))
    app_settings = next(entry["buildSettings"] for entry in settings if entry["target"] == SCHEME)
    if app_settings["PRODUCT_BUNDLE_IDENTIFIER"] != APP:
        raise ValueError(f"The production archive must use bundle {APP}.")
    current = {"bundle": APP, "fingerprint": digest, "sha": command("git", "rev-parse", "HEAD"),
               "version": app_settings["MARKETING_VERSION"], "configuration": configuration,
               "minimum": int(app_settings["CURRENT_PROJECT_VERSION"].split(".")[0])}
    intents = Intents(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_REPOSITORY_ID"], os.environ["GH_TOKEN"])
    decision, intent, build = choose_upload(store, intents, current, group, os.environ["GITHUB_EVENT_NAME"] == "schedule",
                                            datetime.now(timezone.utc).date().isoformat())
    if decision == "unchanged":
        report(f"Skipped archive and upload. Production build {build['attributes']['version']} has identical shipping inputs. "
               "The configured internal TestFlight group has access.", build)
    elif decision == "daily-limit":
        report("Skipped archive and upload. Today's UTC production upload slot has been used or reserved.")
    else:
        store.internal_group(group)
        subprocess.run(["git", "merge-base", "--is-ancestor", intent["sha"], current["sha"]], check=True)
        path.write_text(json.dumps(intent) + "\n")
        output(upload="true", reserve=str(decision == "new").lower(), artifact=artifact_name(intent["build"]),
               source=intent["sha"])
        report(f"Planned {APP} {intent['version']} ({intent['build']}) from main commit `{intent['sha']}`. "
               f"Shipping inputs SHA-256 `{intent['fingerprint']}`.")


def archive_and_upload(intent, key, scratch):
    if command("git", "rev-parse", "HEAD") != intent["sha"]:
        raise ValueError("The checkout does not match the reserved production archive commit.")
    team = os.environ["APPLE_TEAM_ID"]
    profile = os.environ["TESTFLIGHT_PROFILE_UUID"]
    archive = scratch / "GameJournal.xcarchive"
    subprocess.run([
        "xcodebuild", *archive_arguments(intent["configuration"]),
        "-archivePath", str(archive), "-derivedDataPath", str(scratch / "DerivedData"),
        f"DEVELOPMENT_TEAM={team}", f"CODE_SIGN_STYLE={EXPORT_OPTIONS['signingStyle'].title()}",
        f"CODE_SIGN_IDENTITY={EXPORT_OPTIONS['signingCertificate']}",
        f"PROVISIONING_PROFILE_SPECIFIER={profile}", f"CURRENT_PROJECT_VERSION={intent['build']}", "archive",
    ], check=True)
    with (archive / "Products/Applications/GameJournal.app/Info.plist").open("rb") as file:
        app = plistlib.load(file)
    if (app["CFBundleIdentifier"], app["CFBundleShortVersionString"], app["CFBundleVersion"]) != (
        APP, intent["version"], intent["build"]
    ):
        raise ValueError("The archive's bundle, version, or build number does not match the production plan.")
    if app.get("ITSAppUsesNonExemptEncryption") is not False:
        raise ValueError("The production archive must contain ITSAppUsesNonExemptEncryption as Boolean false.")
    options = scratch / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(dict(EXPORT_OPTIONS, teamID=team, provisioningProfiles={APP: profile})))
    subprocess.run([
        "xcodebuild", "-exportArchive", "-archivePath", str(archive), "-exportPath", str(scratch / "export"),
        "-exportOptionsPlist", str(options), "-allowProvisioningUpdates", "-authenticationKeyPath", str(key),
        "-authenticationKeyID", os.environ["ASC_KEY_ID"], "-authenticationKeyIssuerID", os.environ["ASC_ISSUER_ID"],
    ], check=True)


def main():
    mode = sys.argv[1]
    if mode not in ("plan", "archive", "publish") or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise ValueError("The TestFlight upload runs on a GitHub-hosted runner.")
    runner_temp = Path(os.environ["RUNNER_TEMP"])
    path = runner_temp / INTENT
    group = os.environ["ASC_INTERNAL_GROUP_ID"]
    if not group:
        raise ValueError("Set ASC_INTERNAL_GROUP_ID in the production environment.")
    with tempfile.TemporaryDirectory(prefix="testflight-key-", dir=runner_temp) as scratch:
        key_id = os.environ["ASC_KEY_ID"]
        if not re.fullmatch(r"[A-Z0-9]+", key_id):
            raise ValueError("Set the App Store Connect team key ID in the production environment.")
        key = Path(scratch) / f"AuthKey_{key_id}.p8"
        key.write_text(os.environ.pop("ASC_PRIVATE_KEY"))
        key.chmod(0o600)
        if mode == "archive":
            archive_and_upload(json.loads(path.read_text()), key, Path(scratch))
            return
        store = AppStore(key, key_id, os.environ["ASC_ISSUER_ID"])
        if mode == "plan":
            plan(store, path, group)
        else:
            intent = json.loads(path.read_text())
            build = publish(store, intent, group)
            report(f"Apple processed {APP} {intent['version']} ({intent['build']}) as VALID. "
                   f"The build is assigned to the internal TestFlight group. App Store Connect build ID `{build['id']}`.", build)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} exited with status {error.returncode}.")
    except (KeyError, ValueError, RuntimeError, TimeoutError) as error:
        sys.exit(str(error))
