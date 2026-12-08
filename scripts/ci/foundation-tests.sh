#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output="$PWD/build/ci/foundation"
mkdir -p "$output/scratch"
xcrun swiftc -module-cache-path "$output/ModuleCache" \
  GameJournal/Models.swift GameJournal/JournalSync.swift GameJournal/Store.swift \
  Tests/main.swift -o "$output/model-tests"
TMPDIR="$output/scratch" "$output/model-tests"
xcrun swiftc -module-cache-path "$output/ModuleCache" \
  GameJournal/Models.swift GameJournal/JournalSync.swift GameJournal/Store.swift \
  Tests/StoreTests.swift Tests/SyncStorageScenarios.swift \
  -o "$output/store-tests"
"$output/store-tests" "$output/scratch"
