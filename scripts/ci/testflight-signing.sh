#!/bin/bash
set -euo pipefail

if [[ ${RUNNER_ENVIRONMENT:-} != github-hosted ]]; then
  echo 'Production signing requires a GitHub-hosted runner.' >&2
  exit 1
fi

signing_error() {
  local message='Production signing setup failed. Verify the Apple Distribution certificate, password, and App Store profile in testflight-production.'
  printf '%s\n' "$message" >&2
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
    printf '%s\n' "$message" >> "$GITHUB_STEP_SUMMARY"
  fi
}
if [[ -z ${APPLE_TEAM_ID:-} || -z ${APPLE_DISTRIBUTION_P12_BASE64:-} ||
      -z ${APPLE_PROVISIONING_PROFILE_BASE64:-} ]]; then
  signing_error
  exit 1
fi
trap signing_error ERR

umask 077
scratch=$(mktemp -d "$RUNNER_TEMP/testflight-signing.XXXXXX")
keychain="$scratch/testflight.keychain-db"
installed_profile=''
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  if [[ -n "$installed_profile" ]]; then
    rm -f "$installed_profile"
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT

printf '%s' "$APPLE_DISTRIBUTION_P12_BASE64" | base64 -D > "$scratch/distribution.p12"
printf '%s' "$APPLE_PROVISIONING_PROFILE_BASE64" | base64 -D > "$scratch/distribution.mobileprovision"
security cms -D -i "$scratch/distribution.mobileprovision" > "$scratch/profile.plist"
profile_uuid=$(plutil -extract UUID raw -o - "$scratch/profile.plist")
if [[ ! "$profile_uuid" =~ ^[[:xdigit:]-]{36}$ ]] ||
   [[ $(plutil -extract TeamIdentifier.0 raw -o - "$scratch/profile.plist") != "$APPLE_TEAM_ID" ]] ||
   [[ $(plutil -extract Entitlements.application-identifier raw -o - "$scratch/profile.plist") != *.app.luis.GameJournal ]]; then
  echo 'Use the production App Store distribution profile for app.luis.GameJournal.' >&2
  signing_error
  exit 1
fi

profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
profile="$profiles/$profile_uuid.mobileprovision"
if [[ -e "$profile" ]]; then
  echo 'The production provisioning profile is already installed on this runner.' >&2
  exit 1
fi
installed_profile="$profile"
cp "$scratch/distribution.mobileprovision" "$installed_profile"

password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$scratch/distribution.p12" -k "$keychain" -P "${APPLE_DISTRIBUTION_P12_PASSWORD:-}" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
unset APPLE_DISTRIBUTION_P12_BASE64 APPLE_DISTRIBUTION_P12_PASSWORD APPLE_PROVISIONING_PROFILE_BASE64

trap - ERR
TESTFLIGHT_PROFILE_UUID="$profile_uuid" python3 -B "$(dirname "$0")/testflight.py" archive
