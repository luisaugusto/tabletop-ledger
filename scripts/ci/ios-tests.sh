#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# xcodebuild discovers devices in the default CoreSimulator set. Both CI
# modes create a fresh simulator and never boot, erase, or reuse existing ones.
if [[ $# -ne 1 ]]; then
  echo 'Usage: ios-tests.sh {--disposable-host|--self-hosted-ci}' >&2
  exit 2
fi
case "$1" in
  --disposable-host) ;;
  --self-hosted-ci)
    if [[ ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != self-hosted ]]; then
      echo 'The self-hosted mode is for a GitHub Actions runner only.' >&2
      exit 2
    fi
    ;;
  *)
    echo 'Usage: ios-tests.sh {--disposable-host|--self-hosted-ci}' >&2
    exit 2
    ;;
esac
mkdir -p build/ci
# Never reuse a result bundle or coverage report from a previous run.
rm -f build/ci/coverage.json build/ci/coverage.md
if [[ -e build/ci/TestResults.xcresult ]]; then
  echo 'Remove or move build/ci/TestResults.xcresult before starting a new run.' >&2
  exit 1
fi
# Inspect runtime metadata only; never select, erase, or boot an existing device.
device=''
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device"
  fi
}
trap cleanup EXIT
xcrun simctl list runtimes --json > build/ci/runtimes.json
runtime=$(python3 - <<'PY'
import json
with open('build/ci/runtimes.json') as file:
    runtimes = [r for r in json.load(file)['runtimes']
                if r.get('isAvailable')
                and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')
                and ('supportedDeviceTypes' not in r or any(
                    device['identifier'] == 'com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro'
                    for device in r['supportedDeviceTypes']))]
if not runtimes:
    raise SystemExit('No available iPhone 16 Pro runtime; install one outside this check.')
print(max(runtimes, key=lambda r: tuple(map(int, r['version'].split('.'))))['identifier'])
PY
)
device=$(xcrun simctl create "Ledger CI $(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -configuration Debug -destination "platform=iOS Simulator,id=$device" \
  -derivedDataPath build/ci/DerivedData \
  -clonedSourcePackagesDirPath build/ci/SourcePackages \
  -disableAutomaticPackageResolution -parallel-testing-enabled NO \
  -enableCodeCoverage YES -resultBundlePath build/ci/TestResults.xcresult \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
xcrun xccov view --report --json build/ci/TestResults.xcresult > build/ci/coverage.json
