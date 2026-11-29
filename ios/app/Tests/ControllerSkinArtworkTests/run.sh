#!/usr/bin/env bash
# run.sh — compile and run the skin artwork unit tests with swiftc.
#
# Pure Swift (Foundation + CoreGraphics), no UIKit, no simulator, no app target:
# it compiles the iOS sources under ios/app/Sources/ControllerSkin plus the two
# pure M4/M5 files (SkinArtworkGeometry, SkinScreenSupport) and this test folder.
# Intended for the macOS build VM.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources/ControllerSkin"
ARTWORK="$ROOT/ios/app/Sources/ControllerSkinArtwork"
OUT="/tmp/3ds2apple-skin-artwork-tests"
mkdir -p "$OUT"

echo "compiling skin artwork tests"
echo "  sources: $SOURCES + $ARTWORK/{SkinArtworkGeometry,SkinScreenSupport}.swift"
echo "  tests:   $DIR"

swiftc -swift-version 5 -Onone -g -o "$OUT/skin-artwork-tests" \
    "$SOURCES"/*.swift \
    "$ARTWORK/SkinArtworkGeometry.swift" \
    "$ARTWORK/SkinScreenSupport.swift" \
    "$DIR"/*.swift
echo "running"
"$OUT/skin-artwork-tests"
