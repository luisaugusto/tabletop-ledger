#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
lab=tools/tablearchive
out="$PWD/build/tablearchive"
mkdir -p "$out"
device="${2:-booted}"
sources=(GameJournal/AnalyticsConsent.swift "$lab/TableArchive.swift" "$lab/IsolatedDiagnostics.swift")
compile() {
    xcrun --sdk iphonesimulator swiftc -DDEBUG -warnings-as-errors \
        -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
        "${sources[@]}" "$@"
}

case "${1:-test}" in
    test)
        compile "$lab/Comparison.swift" "$lab/Checks.swift" -o "$out/checks"
        xcrun simctl spawn "$device" "$out/checks"
        ;;
    demo)
        app="$out/TableArchiveLab.app"
        mkdir -p "$app"
        cp "$lab/Info.plist" "$app/"
        compile GameJournal/Theme.swift GameJournal/LaunchExperience.swift "$lab/Demo.swift" -o "$app/TableArchiveLab"
        xcrun simctl install "$device" "$app"
        xcrun simctl launch --terminate-running-process "$device" dev.ledger.TableArchiveLab "${3:-Matches}"
        ;;
    build-comparison|compare-live)
        compile -DLIVE_COMPARISON "$lab/Comparison.swift" -o "$out/compare"
        if [[ "$1" == compare-live ]]; then
            xcrun simctl spawn "$device" "$out/compare"
        fi
        ;;
    *)
        echo "Usage: bash $lab/run.sh [test|demo|build-comparison|compare-live] [booted-device-udid] [demo-response]" >&2
        exit 2
        ;;
esac
