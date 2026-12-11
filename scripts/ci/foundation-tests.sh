#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --coverage ) ]]; then
  echo 'Usage: foundation-tests.sh [--coverage]' >&2
  exit 2
fi
output="$PWD/build/ci/foundation"
mkdir -p "$output/scratch"

run_suite() {
  local name="$1"
  shift
  local binary="$output/$name"
  if [[ "${collect_coverage}" == yes ]]; then
    rm -f "$binary.profraw" "$binary.profdata" "$binary.lcov"
    xcrun swiftc -profile-generate -profile-coverage-mapping \
      -module-cache-path "$output/ModuleCache" "$@" -o "$binary"
    LLVM_PROFILE_FILE="$binary.profraw" TMPDIR="$output/scratch" "$binary" "$output/scratch"
    xcrun llvm-profdata merge -sparse "$binary.profraw" -o "$binary.profdata"
    xcrun llvm-cov export --format=lcov --instr-profile="$binary.profdata" \
      "$binary" > "$binary.lcov"
  else
    xcrun swiftc -module-cache-path "$output/ModuleCache" "$@" -o "$binary"
    TMPDIR="$output/scratch" "$binary" "$output/scratch"
  fi
}

collect_coverage=no
if [[ "${1:-}" == --coverage ]]; then collect_coverage=yes; fi
# Validate both lists before compiling. Pass each path as a literal argument,
# never as shell code, compiler options, or a Swift response file.
model_sources="$(python3 scripts/ci/foundation_sources.py model-tests)"
store_sources="$(python3 scripts/ci/foundation_sources.py store-tests)"
model_args=()
while IFS= read -r path; do model_args+=("$path"); done <<< "$model_sources"
store_args=()
while IFS= read -r path; do store_args+=("$path"); done <<< "$store_sources"
run_suite model-tests "${model_args[@]}"
run_suite store-tests "${store_args[@]}"
