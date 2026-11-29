#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/collector-src"
build="$(mktemp -d "${TMPDIR:-/tmp}/wifi-dtw-checks.XXXXXX")"
trap 'rm -rf "$build"' EXIT

xcrun swiftc -parse-as-library -module-cache-path "$build/module-cache" \
    "$src/WiFiScanner.swift" "$src/CollectionModel.swift" "$src/FingerprintDataset.swift" \
    "$src/ScanAlignment.swift" "$src/KNN.swift" "$root/tests/ScanAlignmentChecks.swift" -o "$build/check"
"$build/check"
