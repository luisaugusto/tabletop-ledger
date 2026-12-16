"""Production catalog rollout shared by TestFlight and Monday's reserved archive."""

import base64
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
from xml.parsers.expat import ExpatError

from testflight_inputs import APP

FLAG = "LEDGER_ATTESTED_CATALOG"
ENDPOINT = "https://api.luis.app/api/board-games"
PLIST = "GoogleService-Info.plist"
PREPARED = "testflight-production-firebase.plist"
ATTEST = "com.apple.developer.devicecheck.appattest-environment"
FIREBASE_KEYS = {
    "PLIST_VERSION", "BUNDLE_ID", "GOOGLE_APP_ID", "PROJECT_ID", "GCM_SENDER_ID", "API_KEY",
    "CLIENT_ID", "REVERSED_CLIENT_ID", "ANDROID_CLIENT_ID", "DATABASE_URL", "STORAGE_BUCKET",
    "IS_ADS_ENABLED", "IS_ANALYTICS_ENABLED", "IS_APPINVITE_ENABLED", "IS_GCM_ENABLED", "IS_SIGNIN_ENABLED",
}


def decode_plist(data):
    # Xcode can convert XML resources to binary plists. Compare canonical contents.
    try:
        return plistlib.loads(data)
    except (ValueError, plistlib.InvalidFileException, ExpatError):
        raise ValueError("Invalid production Firebase plist.") from None


def firebase_digest(data):
    info = decode_plist(data)
    env = os.environ
    number = env.get("LEDGER_FIREBASE_PROJECT_NUMBER", "")
    app_id = env.get("LEDGER_FIREBASE_PRODUCTION_APP_ID", "")
    project = env.get("LEDGER_FIREBASE_PROJECT_ID", "")
    if (not isinstance(info, dict) or info.keys() - FIREBASE_KEYS
            or not all(isinstance(value, (str, bool)) for value in info.values())
            or not re.fullmatch(r"[1-9][0-9]*", number)
            or not re.fullmatch(rf"1:{number}:ios:[a-f0-9]+", app_id)
            or not project or info.get("PROJECT_ID") != project
            or info.get("BUNDLE_ID") != APP or info.get("GOOGLE_APP_ID") != app_id
            or info.get("GCM_SENDER_ID") != number or info.get("PLIST_VERSION") != "1"
            or not isinstance(info.get("API_KEY"), str) or not info["API_KEY"].strip()):
        raise ValueError("Check the shared Firebase project and production iOS registration for app.luis.GameJournal.")
    return hashlib.sha256(plistlib.dumps(info)).hexdigest()


def internal_only(intent):
    return (intent.get("catalog") or {}).get("internal_only", False)


def check_rollout(intent):
    """An older reservation without catalog metadata is always keyless."""
    env = os.environ
    manual = env.get("LEDGER_CATALOG_INTERNAL_ONLY") == "true"
    if manual and ("week" in intent or env.get("TESTFLIGHT_RELEASE_CANDIDATE") == "true"
                   or env.get("GITHUB_EVENT_NAME") != "workflow_dispatch"
                   or env.get("GITHUB_WORKFLOW_REF") !=
                   "tabletop-ledger/tabletop-ledger/.github/workflows/testflight.yml@refs/heads/main"):
        raise ValueError("Use a direct Production TestFlight dispatch on main for the Internal Only smoke test.")
    approved = env.get("LEDGER_CATALOG_APPROVED_SHA256", "")
    catalog = intent.get("catalog")
    if catalog is not None and (
        not isinstance(catalog, dict) or set(catalog) != {"firebase_sha256", "internal_only"}
        or not isinstance(catalog["firebase_sha256"], str)
        or not re.fullmatch(r"[a-f0-9]{64}", catalog["firebase_sha256"])
    ):
        raise ValueError("Invalid production catalog provenance.")
    if (internal_only(intent) is not manual
            or (not manual and (catalog or {}).get("firebase_sha256", "") != approved)):
        raise ValueError("Catalog mode or Firebase configuration differs from the approved rollout. "
                         "Restore the reserved configuration or wait for a new reservation.")


def plan_catalog():
    encoded = os.environ.pop("LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64", "")
    manual = os.environ.get("LEDGER_CATALOG_INTERNAL_ONLY") == "true"
    if not manual and not os.environ.get("LEDGER_CATALOG_APPROVED_SHA256"):
        return None, None
    try:
        data = base64.b64decode("".join(encoded.split()), validate=True)
    except ValueError:
        raise ValueError("Invalid production Firebase plist encoding.") from None
    catalog = {"firebase_sha256": firebase_digest(data), "internal_only": manual}
    check_rollout({"catalog": catalog})
    return catalog, data


def check_baseline(configuration, settings):
    # Production always starts from the unflagged app Release configuration.
    conditions = settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split()
    conditions += re.findall(r"(?:^|\s)-D\s*(\w+)", settings.get("OTHER_SWIFT_FLAGS", ""))
    debug = any(name == "DEBUG" or ("DEBUG" in name and name.startswith(("LEDGER_", "FIREBASE_")))
                for name in conditions)
    if configuration != "Release" or FLAG in conditions or debug:
        raise ValueError("Use the unflagged, non-debug Release configuration as the production archive baseline.")


def require_client(root):
    # A compiler define is a no-op on source predating the authenticated client.
    if not any(re.search(r"(?m)^\s*#(?:if|elseif)\b.*\bLEDGER_ATTESTED_CATALOG\b", path.read_text())
               for path in (root / "GameJournal").rglob("*.swift")):
        raise ValueError("This source lacks the authenticated catalog client. Complete #175 and verify #176 first.")


def prepare_archive(intent, settings, scratch):
    check_rollout(intent)
    if not intent.get("catalog"):
        return None
    if intent["configuration"] != "Release" or intent["bundle"] != APP:
        raise ValueError("The authenticated production catalog requires the Release app target.")
    require_client(Path.cwd())
    prepared = Path(os.environ["RUNNER_TEMP"]) / PREPARED
    if not prepared.is_file() or prepared.is_symlink():
        raise ValueError("Missing the production Firebase plist prepared during planning.")
    resource = scratch / PLIST
    prepared.replace(resource)
    verify_plist(resource, intent)
    entitlements = plistlib.loads(Path("GameJournal/GameJournal.entitlements").read_bytes())
    entitlements[ATTEST] = "production"
    path = scratch / "GameJournal.entitlements"
    path.write_bytes(plistlib.dumps(entitlements))
    settings.update(SWIFT_ACTIVE_COMPILATION_CONDITIONS=f"$(inherited) {FLAG}", CODE_SIGN_ENTITLEMENTS=str(path))
    return resource


def verify_plist(path, intent):
    if not path.is_file() or path.is_symlink():
        raise ValueError("Missing production GoogleService-Info.plist.")
    digest = hashlib.sha256(plistlib.dumps(decode_plist(path.read_bytes()))).hexdigest()
    if digest != intent["catalog"]["firebase_sha256"]:
        raise ValueError("Production Firebase plist does not match the reservation.")


def verify_catalog(app, executable, intent):
    if not intent.get("catalog"):
        return
    verify_plist(app / PLIST, intent)
    binary = executable.read_bytes()
    if ENDPOINT.encode() not in binary or b"X-Firebase-AppCheck" not in binary:
        raise ValueError("Missing the shared catalog endpoint or App Check header in the production executable.")
    try:
        signed = plistlib.loads(subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", str(executable)], stderr=subprocess.DEVNULL))
    except (subprocess.CalledProcessError, plistlib.InvalidFileException, ExpatError, ValueError):
        raise ValueError("Cannot verify the signed production App Attest entitlements.") from None
    team = os.environ["APPLE_TEAM_ID"]
    if (signed.get(ATTEST) != "production" or signed.get("get-task-allow", False) is not False
            or signed.get("com.apple.developer.team-identifier") != team
            or signed.get("application-identifier") != f"{team}.{APP}"):
        raise ValueError("Require signed production App Attest entitlements for the production team and bundle.")


def describe(intent):
    catalog = intent.get("catalog")
    if not catalog:
        return "Catalog keyless."
    audience = "TestFlight Internal Only" if internal_only(intent) else "production"
    return f"Authenticated catalog ({audience}). Firebase SHA-256 `{catalog['firebase_sha256']}`."
