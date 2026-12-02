#!/usr/bin/env bash
# run.sh — compile and run the DLC unit tests with swiftc.
#
# Pure Swift (Foundation only), no UIKit, no simulator, no app target: it
# compiles the DLC model sources plus this test folder and runs the executable.
# Intended for the macOS build VM; it also works on any Mac with the Xcode
# command line tools.
#
#   bash ios/app/Tests/DLCTests/run.sh
#
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources"
OUT="/tmp/3ds2apple-dlc-tests"
mkdir -p "$OUT"

echo "compiling DLC tests"
echo "  sources: $SOURCES (DLCModels.swift, GameInfo.swift, Localization.swift)"
echo "  tests:   $DIR"

swiftc -swift-version 5 -Onone -g -o "$OUT/dlc-tests" \
    "$SOURCES/DLCModels.swift" \
    "$SOURCES/GameInfo.swift" \
    "$SOURCES/Localization.swift" \
    "$DIR"/*.swift
echo "running"
"$OUT/dlc-tests"
