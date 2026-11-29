#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/collector-src"
build="$(mktemp -d "${TMPDIR:-/tmp}/wifi-dtw-eval.XXXXXX")"
trap 'rm -rf "$build"' EXIT

xcrun swiftc -O -parse-as-library -module-cache-path "$build/module-cache" \
    "$src/WiFiScanner.swift" "$src/CollectionModel.swift" "$src/FingerprintDataset.swift" \
    "$src/ScanAlignment.swift" "$src/KNN.swift" "$root/scripts/EvaluateDTW.swift" -o "$build/evaluate"
"$build/evaluate" "${1:-"$root/samples"}"
