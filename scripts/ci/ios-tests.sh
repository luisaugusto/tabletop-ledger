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
report_dir="${IOS_TEST_REPORT_DIR:-build/ci}"
mkdir -p "$report_dir"
# CI supplies a new directory per attempt. Keep the guard for manual runs.
if [[ -e "$report_dir/TestResults.xcresult" ]]; then
  printf 'Remove or move %s/TestResults.xcresult before starting a new run.\n' "$report_dir" >&2
  exit 1
fi
rm -f "$report_dir/coverage.json" "$report_dir/coverage.md"
timings="$report_dir/ios-timings.tsv"
: > "$timings" || true
phase=simulator-setup
phase_started=$SECONDS
record_phase() {
  printf '%s\t%s\t%s\n' "$phase" "$((SECONDS - phase_started))" "$1" >> "$timings" || true
}
next_phase() {
  record_phase 0
  phase=$1
  phase_started=$SECONDS
}
# Inspect runtime metadata only; never select, erase, or boot an existing device.
device=''
cleanup() {
  record_phase "$?"
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device"
  fi
}
trap cleanup EXIT
xcrun simctl list runtimes --json > "$report_dir/runtimes.json"
runtime=$(python3 - "$report_dir/runtimes.json" <<'PY'
import json
import sys
with open(sys.argv[1]) as file:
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
printf '%s\n' "$runtime" > "$report_dir/runtime.txt" || true
# XCTest runs on one Simulator in the runner's native architecture. Keep the
# app and Swift packages on the same slice; the separate preview build is universal.
simulator_arch=$(uname -m)
case "$simulator_arch" in
  arm64|x86_64) ;;
  *) printf 'Unsupported Simulator host architecture: %s\n' "$simulator_arch" >&2; exit 2 ;;
esac
device=$(xcrun simctl create "Ledger CI $(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")
next_phase xcodebuild
xcodebuild -project GameJournal.xcodeproj -scheme GameJournal \
  -configuration Debug -destination "platform=iOS Simulator,id=$device" \
  -derivedDataPath build/ci/DerivedData \
  -clonedSourcePackagesDirPath build/ci/SourcePackages \
  -disableAutomaticPackageResolution -parallel-testing-enabled NO \
  -enableCodeCoverage YES -resultBundlePath "$report_dir/TestResults.xcresult" \
  ARCHS="$simulator_arch" ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
next_phase coverage-export
xcrun xccov view --report --json "$report_dir/TestResults.xcresult" > "$report_dir/coverage.json"
