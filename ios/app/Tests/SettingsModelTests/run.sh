#!/usr/bin/env bash
# run.sh — compile and run the SettingsModel unit tests with swiftc.
#
# Pure Swift (Foundation only), no UIKit, no simulator, no app target: it
# compiles SystemSettingsModel.swift, the app's Localization.swift (for the L10n
# lookups) plus this test folder and runs the executable. Intended for the macOS
# build VM.
#
#   bash ios/app/Tests/SettingsModelTests/run.sh
#
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources"
OUT="/tmp/3ds2apple-settings-model-tests"
mkdir -p "$OUT"

echo "compiling SettingsModel tests"
echo "  sources: $SOURCES (SystemSettingsModel.swift, Localization.swift)"
echo "  tests:   $DIR"

swiftc -swift-version 5 -Onone -g -o "$OUT/settings-model-tests" \
    "$SOURCES/SystemSettingsModel.swift" \
    "$SOURCES/AOTUnavailableReason.swift" \
    "$SOURCES/CameraFrameMath.swift" \
    "$SOURCES/AmiiboStore.swift" \
    "$SOURCES/SharedFontSupport.swift" \
    "$SOURCES/ConsoleFontFile.swift" \
    "$SOURCES/Localization.swift" \
    "$DIR"/*.swift
echo "running"
"$OUT/settings-model-tests"
