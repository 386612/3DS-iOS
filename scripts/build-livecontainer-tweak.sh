#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT/build/livecontainer}"
mkdir -p "$OUT_DIR"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos clang \
  -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=16.0 \
  -O2 \
  -fvisibility=default \
  -dynamiclib \
  -Wl,-install_name,@rpath/GamePackLoader.dylib \
  -o "$OUT_DIR/GamePackLoader.dylib" \
  "$ROOT/tools/livecontainer/GamePackLoader.c"

file "$OUT_DIR/GamePackLoader.dylib"
echo "Built: $OUT_DIR/GamePackLoader.dylib"
