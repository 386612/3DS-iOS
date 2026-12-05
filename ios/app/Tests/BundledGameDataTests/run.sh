#!/usr/bin/env bash
# run.sh — compile and run the bundled update/DLC unit tests with swiftc.
#
# Pure Swift (Foundation only), no UIKit, no simulator, no app target: it
# compiles the Foundation-only data model sources plus this test folder and runs
# the executable. Intended for the macOS build VM; it also runs on a Linux host
# (the local Swift toolchain from the ios-ui manual, section 3.2) using a small
# L10n stub instead of the Combine-based Localization.swift.
#
#   bash ios/app/Tests/BundledGameDataTests/run.sh
#   SWIFTC=/path/to/swiftc bash ios/app/Tests/BundledGameDataTests/run.sh
#
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources"
OUT="${TMPDIR:-/tmp}/3ds2apple-bundled-data-tests"
mkdir -p "$OUT"

SWIFTC="${SWIFTC:-}"
if [[ -z "$SWIFTC" ]]; then
    if command -v swiftc >/dev/null 2>&1; then
        SWIFTC="$(command -v swiftc)"
    elif [[ -x /mnt/data/tmp/swift-toolchain/usr/bin/swiftc ]]; then
        SWIFTC=/mnt/data/tmp/swift-toolchain/usr/bin/swiftc
        export LD_LIBRARY_PATH="/mnt/data/tmp/swift-toolchain/libshim:/mnt/data/tmp/swift-toolchain/usr/lib/swift/linux${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    else
        echo "swiftc not found; set SWIFTC=/path/to/swiftc" >&2
        exit 2
    fi
fi

LOC_SOURCE="$SOURCES/Localization.swift"
if [[ "$(uname -s)" != "Darwin" ]]; then
    LOC_SOURCE="$DIR/L10nStub.swift"
fi

echo "compiling BundledGameData tests"
echo "  swiftc:  $SWIFTC"
echo "  sources: $SOURCES (BundledGameData, DLCModels, GameInfo, GameCatalog, AOTUnavailableReason, $LOC_SOURCE)"
echo "  tests:   $DIR"

"$SWIFTC" -swift-version 5 -Onone -g -o "$OUT/bundled-data-tests" \
    "$SOURCES/BundledGameData.swift" \
    "$SOURCES/DLCModels.swift" \
    "$SOURCES/GameInfo.swift" \
    "$SOURCES/GameCatalog.swift" \
    "$SOURCES/AOTUnavailableReason.swift" \
    "$LOC_SOURCE" \
    "$DIR/Main.swift" \
    "$DIR/TestSupport.swift" \
    "$DIR/BundledGameDataTests.swift"
echo "running"
"$OUT/bundled-data-tests"
