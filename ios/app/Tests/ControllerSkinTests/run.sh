#!/usr/bin/env bash
# run.sh — compile and run the ControllerSkin unit tests with swiftc.
#
# Pure Swift (Foundation + CoreGraphics), no UIKit, no simulator, no app target:
# it compiles the iOS sources under ios/app/Sources/ControllerSkin plus this test
# folder and runs the executable. Intended for the macOS build VM; it also works
# on any Mac with the Xcode command line tools.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources/ControllerSkin"
OUT="/tmp/3ds2apple-controller-skin-tests"
mkdir -p "$OUT"

echo "compiling ControllerSkin tests"
echo "  sources: $SOURCES"
echo "  tests:   $DIR"

swiftc -swift-version 5 -Onone -g -o "$OUT/skin-tests" "$SOURCES"/*.swift "$DIR"/*.swift
echo "running"
"$OUT/skin-tests"
