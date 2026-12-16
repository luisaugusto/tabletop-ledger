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
FIREBASE_SETTINGS = (
    "LEDGER_FIREBASE_PROJECT_ID", "LEDGER_FIREBASE_PROJECT_NUMBER",
    "LEDGER_FIREBASE_PRODUCTION_APP_ID", "LEDGER_FIREBASE_PREVIEW_APP_ID",
)
FIREBASE_KEYS = {
    "PLIST_VERSION", "BUNDLE_ID", "GOOGLE_APP_ID", "PROJECT_ID", "GCM_SENDER_ID", "API_KEY",
    "CLIENT_ID", "REVERSED_CLIENT_ID", "ANDROID_CLIENT_ID", "DATABASE_URL", "STORAGE_BUCKET",
    "IS_ADS_ENABLED", "IS_ANALYTICS_ENABLED", "IS_APPINVITE_ENABLED", "IS_GCM_ENABLED", "IS_SIGNIN_ENABLED",
}


def decode_plist(data):
    # Xcode can convert XML resources to binary plists. Compare canonical contents.
    try:
        info = plistlib.loads(data)
        if not isinstance(info, dict):
            raise ValueError
        return info
    except (TypeError, ValueError, plistlib.InvalidFileException, ExpatError):
        raise ValueError("Invalid production Firebase plist.") from None


def firebase_digest(data, settings):
    info = decode_plist(data)
    if (not isinstance(settings, dict) or settings.keys() != set(FIREBASE_SETTINGS)
            or not all(isinstance(value, str) for value in settings.values())):
        raise ValueError("Require all four Firebase settings for the production catalog.")
    number = settings["LEDGER_FIREBASE_PROJECT_NUMBER"]
    app_id = settings["LEDGER_FIREBASE_PRODUCTION_APP_ID"]
    preview_id = settings["LEDGER_FIREBASE_PREVIEW_APP_ID"]
    project = settings["LEDGER_FIREBASE_PROJECT_ID"]
    if (info.keys() - FIREBASE_KEYS
            or not all(isinstance(value, (str, bool)) for value in info.values())
            or not re.fullmatch(r"[1-9][0-9]*", number)
            or app_id == preview_id
            or not all(re.fullmatch(rf"1:{number}:ios:[a-f0-9]+", value) for value in (app_id, preview_id))
            or not re.fullmatch(r"[a-z][a-z0-9-]*[a-z0-9]", project) or info.get("PROJECT_ID") != project
            or info.get("BUNDLE_ID") != APP or info.get("GOOGLE_APP_ID") != app_id
            or info.get("GCM_SENDER_ID") != number or info.get("PLIST_VERSION") != "1"
            or not isinstance(info.get("API_KEY"), str) or not info["API_KEY"].strip() or "$" in info["API_KEY"]):
        raise ValueError("Check the shared Firebase project and distinct production and Preview iOS registrations.")
    # Bind both app IDs to the approval and shipping fingerprint. Only the
    # production ID appears in Google's plist.
    return hashlib.sha256(plistlib.dumps({"settings": settings, PLIST: info})).hexdigest()


def verify_registration(data, settings, intent):
    if firebase_digest(data, settings) != intent["catalog"]["firebase_sha256"]:
        raise ValueError("Production Firebase configuration does not match the reservation.")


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
    settings = {name: os.environ.get(name, "") for name in FIREBASE_SETTINGS}
    catalog = {"firebase_sha256": firebase_digest(data, settings), "internal_only": manual}
    check_rollout({"catalog": catalog})
    # Keep the exact planner inputs together in the private runner handoff.
    return catalog, plistlib.dumps({"settings": settings, PLIST: data}, fmt=plistlib.FMT_BINARY)


def check_baseline(configuration, settings):
    # Production always starts from the unflagged app Release configuration.
    conditions = settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split()
    conditions += re.findall(r"(?:^|\s)-D\s*(\w+)", settings.get("OTHER_SWIFT_FLAGS", ""))
    debug = any(name == "DEBUG" or ("DEBUG" in name and name.startswith(("LEDGER_", "FIREBASE_")))
                for name in conditions)
    if configuration != "Release" or FLAG in conditions or debug:
        raise ValueError("Use the unflagged, non-debug Release configuration as the production archive baseline.")


def client_bindings(root):
    # Use the reserved client's exact dictionary keys, including on weekly retries.
    source = decode_plist((root / "GameJournal/Info.plist").read_bytes())
    template = source.get("LedgerCatalogFirebase")
    if not isinstance(template, dict):
        raise ValueError("The production client requires LedgerCatalogFirebase in GameJournal/Info.plist.")
    placeholders = {token: name for name in FIREBASE_SETTINGS for token in (f"$({name})", f"${{{name}}}")}
    bindings = {field: placeholders.get(value) for field, value in template.items() if isinstance(value, str)}
    if len(template) != len(FIREBASE_SETTINGS) or set(bindings.values()) != set(FIREBASE_SETTINGS):
        raise ValueError("Require the four LedgerCatalogFirebase build settings from the #175 client.")
    return bindings


def require_client(root):
    # A compiler define is a no-op on source predating the authenticated client.
    if not any(re.search(r"(?m)^\s*#(?:if|elseif)\b.*\bLEDGER_ATTESTED_CATALOG\b", path.read_text())
               for path in (root / "GameJournal").rglob("*.swift")):
        raise ValueError("This source lacks the authenticated catalog client. Complete #175 and verify #176 first.")
    client_bindings(root)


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
    inputs = decode_plist(prepared.read_bytes())
    prepared.unlink()
    data, values = inputs.get(PLIST), inputs.get("settings")
    verify_registration(data, values, intent)
    resource = scratch / PLIST
    resource.write_bytes(data)
    resource.chmod(0o600)
    settings.update(values)
    entitlements = plistlib.loads(Path("GameJournal/GameJournal.entitlements").read_bytes())
    entitlements[ATTEST] = "production"
    path = scratch / "GameJournal.entitlements"
    path.write_bytes(plistlib.dumps(entitlements))
    settings.update(SWIFT_ACTIVE_COMPILATION_CONDITIONS=f"$(inherited) {FLAG}", CODE_SIGN_ENTITLEMENTS=str(path))
    return resource


def verify_firebase(app, info, intent):
    bindings = client_bindings(Path.cwd())
    resolved = info.get("LedgerCatalogFirebase")
    if not isinstance(resolved, dict) or resolved.keys() != bindings.keys():
        raise ValueError("Missing or incomplete LedgerCatalogFirebase in the production app.")
    settings = {name: resolved[field] for field, name in bindings.items()}
    path = app / PLIST
    if not path.is_file() or path.is_symlink():
        raise ValueError("Missing production GoogleService-Info.plist.")
    if list(app.rglob(PLIST)) != [path]:
        raise ValueError("Require exactly one bundled production GoogleService-Info.plist.")
    verify_registration(path.read_bytes(), settings, intent)


def verify_catalog(app, info, intent, *, exported=False):
    executable = app / info["CFBundleExecutable"]
    if intent.get("catalog"):
        verify_firebase(app, info, intent)
        binary = executable.read_bytes()
        if ENDPOINT.encode() not in binary or b"X-Firebase-AppCheck" not in binary:
            raise ValueError("Missing the shared catalog endpoint or App Check header in the production executable.")
    elif any(app.rglob(PLIST)):
        raise ValueError("A keyless production app must not contain GoogleService-Info.plist.")

    # Both keyless and authenticated archives must retain the production
    # CloudKit container. Distribution export also pins its environment.
    # codesign's default display format can be a human-readable dictionary
    # rather than a plist. Request XML for both the archive and the export.
    try:
        payload = subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", "--xml", str(executable)],
            stderr=subprocess.DEVNULL)
    except subprocess.CalledProcessError:
        raise ValueError("Cannot read signed production entitlements with codesign.") from None
    try:
        signed = plistlib.loads(payload)
    except (plistlib.InvalidFileException, ExpatError, ValueError):
        raise ValueError("Signed production entitlements are missing or not a readable plist.") from None
    if not isinstance(signed, dict):
        raise ValueError("Signed production entitlements must be a plist dictionary.")
    team = os.environ["APPLE_TEAM_ID"]
    if ((intent.get("catalog") and signed.get(ATTEST) != "production")
            or signed.get("get-task-allow", False) is not False
            or signed.get("com.apple.developer.team-identifier") != team
            or signed.get("application-identifier") != f"{team}.{APP}"):
        raise ValueError("Check the signed production App Attest, team and bundle entitlements.")
    container = f"iCloud.{APP}"
    if (info.get("JournalCloudContainer") != container
            or signed.get("com.apple.developer.icloud-container-identifiers") != [container]
            or signed.get("com.apple.developer.icloud-services") != ["CloudKit"]
            or (exported and signed.get("com.apple.developer.icloud-container-environment") != "Production")):
        raise ValueError("Require the exact signed production CloudKit service, container and export environment.")


def describe(intent):
    catalog = intent.get("catalog")
    if not catalog:
        return "Catalog keyless."
    audience = "TestFlight Internal Only" if internal_only(intent) else "production"
    return f"Authenticated catalog ({audience}). Firebase SHA-256 `{catalog['firebase_sha256']}`."
