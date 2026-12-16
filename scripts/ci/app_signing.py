"""Apply trusted archive overrides to the app only, not SwiftPM targets."""

from contextlib import contextmanager
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import uuid


PROJECT = "GameJournal.xcodeproj"
TARGET = "GameJournal"
APP_TYPE = "com.apple.product-type.application"


def scoped_settings(project, configuration, values, resource=None):
    objects = project["objects"]
    root = objects[project["rootObject"]]
    targets = [objects[key] for key in root["targets"] if objects[key]["name"] == TARGET]
    if len(targets) != 1 or targets[0].get("isa") != "PBXNativeTarget" or targets[0].get("productType") != APP_TYPE:
        raise ValueError(f"Expected one native {TARGET} application target.")
    settings_list = objects[targets[0]["buildConfigurationList"]]
    configs = [objects[key] for key in settings_list["buildConfigurations"] if objects[key]["name"] == configuration]
    if len(configs) != 1:
        raise ValueError(f"Expected one {configuration} build configuration on {TARGET}.")
    settings = configs[0]["buildSettings"]
    # Prevent an SDK-qualified app setting from overriding the scoped values.
    for name in list(settings):
        if name.split("[", 1)[0] in {*values, "PROVISIONING_PROFILE"}:
            del settings[name]
    settings.update(values)

    if resource:
        # Copy the CI-only file through Xcode's resource phase before signing.
        phases = [objects[key] for key in targets[0]["buildPhases"]]
        resources, = [phase for phase in phases if phase["isa"] == "PBXResourcesBuildPhase"]
        reference, build = (uuid.uuid4().hex[:24].upper() for _ in range(2))
        objects[reference] = {"isa": "PBXFileReference", "lastKnownFileType": "text.plist.xml",
                              "path": str(resource.resolve()), "sourceTree": "<absolute>"}
        objects[build] = {"isa": "PBXBuildFile", "fileRef": reference}
        objects[root["mainGroup"]]["children"].append(reference)
        resources["files"].append(build)


def signing_values(team, profile, build):
    return {
        "DEVELOPMENT_TEAM": team,
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": "Apple Distribution",
        "PROVISIONING_PROFILE_SPECIFIER": profile,
        "CURRENT_PROJECT_VERSION": build,
    }


def replace_project(path, data, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".signing-", delete=False) as file:
        try:
            file.write(data)
            file.flush()
            os.chmod(file.name, mode)
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


@contextmanager
def temporary_app_settings(source, configuration, values, *, resource=None):
    """Only use the CI checkout, and restore the exact project on exit."""
    directory = Path(source) / PROJECT
    path = directory / "project.pbxproj"
    if directory.is_symlink() or path.is_symlink() or not path.is_file():
        raise ValueError("The archive must use a regular, checkout-local Xcode project.")
    original = path.read_bytes()
    mode = stat.S_IMODE(path.stat().st_mode)
    xml = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", "--", "-"], input=original)
    project = plistlib.loads(xml)
    scoped_settings(project, configuration, values, resource)
    replace_project(path, plistlib.dumps(project, sort_keys=False), mode)
    try:
        yield
    finally:
        replace_project(path, original, mode)


def archive_preview(source, team, profile, build, bundle, archive, derived):
    settings = dict(signing_values(team, profile, build), PRODUCT_BUNDLE_IDENTIFIER=bundle,
                    INFOPLIST_KEY_CFBundleDisplayName="Ledger Preview")
    with temporary_app_settings(source, "Release", settings):
        subprocess.run([
            "xcodebuild", "-quiet", "-project", str(Path(source) / PROJECT), "-scheme", TARGET,
            "-sdk", "iphoneos", "-destination", "generic/platform=iOS", "-configuration", "Release",
            "-derivedDataPath", derived, "-archivePath", archive, "-disableAutomaticPackageResolution", "archive",
        ], check=True)


if __name__ == "__main__":
    archive_preview(*sys.argv[1:])
