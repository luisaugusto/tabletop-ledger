"""Monday's managed archive and receipt steps. Neither needs the App Store API key."""

import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

import production_catalog as catalog
from app_signing import temporary_app_settings
from testflight import (INTENT, output, report, require_monday_runner, run_archive_command,
                        validate_candidate, verify_app, verify_archive)
from testflight_inputs import APP, SCHEME, archive_arguments, command


def managed_settings(intent, team):
    # Resolve NoMac's xcconfig for the application. Applying it globally to the
    # archive can force the app provisioning profile onto SwiftPM resource bundles.
    settings = json.loads(command("xcodebuild", *archive_arguments(intent["configuration"]),
                                  "-xcconfig", os.environ["NOMAC_XCCONFIG"], "-showBuildSettings", "-json"))
    app, = [row["buildSettings"] for row in settings if row["target"] == SCHEME]
    if (app["PRODUCT_BUNDLE_IDENTIFIER"] != APP or app["MARKETING_VERSION"] != intent["version"]
            or app["DEVELOPMENT_TEAM"] != team):
        raise ValueError("NoMac signing settings do not match the production team, bundle and reserved version.")
    signing = {key: app[key] for key in ("DEVELOPMENT_TEAM", "CODE_SIGN_IDENTITY", "CODE_SIGN_STYLE",
                                         "PROVISIONING_PROFILE_SPECIFIER", "PROVISIONING_PROFILE") if app.get(key)}
    # NoMac's suggested number is independent of our shared production sequence.
    return dict(signing, CURRENT_PROJECT_VERSION=intent["build"])


def export_options(team):
    options = plistlib.loads(Path(os.environ["NOMAC_EXPORT_OPTIONS"]).read_bytes())
    if (options.get("method") not in ("app-store-connect", "app-store") or options.get("teamID", team) != team
            or set(options.get("provisioningProfiles", {})) - {APP}):
        raise ValueError("Require NoMac App Store export options for the production team and bundle only.")
    # Export locally. The only sender is the pinned NoMac TestFlight action.
    return dict(options, teamID=team, destination="export", manageAppVersionAndBuildNumber=False,
                testFlightInternalTestingOnly=False)


def verify_ipa(ipa, intent):
    with zipfile.ZipFile(ipa) as bundle:
        apps = [name for name in bundle.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(apps) != 1:
            raise ValueError("Expected one application in the exported production IPA.")
        info = plistlib.loads(bundle.read(apps[0]))
        verify_app(info, intent)
        if intent.get("catalog"):
            # Export can re-sign the app. Check the actual IPA before returning
            # its path to the NoMac sender.
            with tempfile.TemporaryDirectory() as directory:
                root = Path(apps[0]).parent
                for name in (catalog.PLIST, info["CFBundleExecutable"]):
                    bundle.extract(str(root / name), directory)
                app = Path(directory) / root
                catalog.verify_catalog(app, app / info["CFBundleExecutable"], intent)


def archive(intent, scratch):
    if command("git", "rev-parse", "HEAD") != intent["sha"]:
        raise ValueError("The checkout does not match the reserved production archive commit.")
    team = os.environ["APPLE_TEAM_ID"]
    if not team or os.environ.get("NOMAC_TEAM_ID") != team:
        raise ValueError("Check the NoMac production team against APPLE_TEAM_ID before signing.")
    if not os.environ.get("NOMAC_XCCONFIG") or not os.environ.get("NOMAC_EXPORT_OPTIONS"):
        raise ValueError("Check the NoMac signing step for the production xcconfig and export options.")
    options = scratch / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(export_options(team)))
    archive_path = scratch / "GameJournal.xcarchive"
    config = intent["configuration"]
    settings = managed_settings(intent, team)
    resource = catalog.prepare_archive(intent, settings, scratch)
    with temporary_app_settings(Path.cwd(), config, settings, resource=resource):
        run_archive_command([
            "xcodebuild", "-quiet", *archive_arguments(config), "-archivePath", str(archive_path),
            "-derivedDataPath", str(scratch / "DerivedData"), "archive",
        ], "NoMac archive failed. Check the production signing setup and Xcode diagnostics.")
    verify_archive(archive_path, intent)
    export = scratch / "export"
    run_archive_command([
        "xcodebuild", "-quiet", "-exportArchive", "-archivePath", str(archive_path),
        "-exportOptionsPlist", str(options), "-exportPath", str(export),
    ], "NoMac export failed. Check the production App Store export settings.")
    ipas = list(export.glob("*.ipa"))
    if len(ipas) != 1:
        raise ValueError("Expected exactly one exported production IPA.")
    verify_ipa(ipas[0], intent)
    return ipas[0]


def acknowledge(intent):
    env = os.environ
    if (not env.get("SENT_UPLOAD_ID") or env.get("SENT_STATE") not in ("processing", "on_testflight")
            or (env.get("SENT_BUNDLE"), env.get("SENT_VERSION"), env.get("SENT_BUILD"))
            != (APP, intent["version"], intent["build"])):
        raise ValueError("NoMac did not confirm the exact reserved upload. Check NoMac and App Store Connect "
                         "before retrying. No selection was attempted.")
    # The receipt artifact contains the unchanged intent. A NoMac upload ID
    # cannot be used in Apple's build relationship.
    report(f"Uploaded {APP} {intent['version']} ({intent['build']}). NoMac acknowledged the send "
           f"({env['SENT_STATE']}). Apple processing and selection still need verification.")


def main():
    require_monday_runner("candidate")
    runner = Path(os.environ["RUNNER_TEMP"])
    intent = json.loads((runner / INTENT).read_text())
    validate_candidate(intent)
    if sys.argv[1:] == ["archive"]:
        with tempfile.TemporaryDirectory(prefix="monday-", dir=runner) as scratch:
            ipa = archive(intent, Path(scratch))
            output(ipa=ipa.replace(runner / "GameJournal.ipa"))
    elif sys.argv[1:] == ["acknowledge"]:
        acknowledge(intent)
    else:
        raise ValueError("Expected archive or acknowledge.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} exited with status {error.returncode}.")
    except (KeyError, ValueError, RuntimeError, zipfile.BadZipFile) as error:
        report(f"Release candidate stopped. {error}")
        sys.exit(str(error))
