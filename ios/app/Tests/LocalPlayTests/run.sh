#!/usr/bin/env bash
# run.sh — compile and run the Local Play model/message unit tests with swiftc.
#
# Pure Swift (Foundation only), no UIKit/Network/FFI, no simulator, no app
# target: it compiles LocalPlayModel.swift + LocalPlayErrorMessage.swift plus
# this test folder and runs the executable. Intended for the macOS build VM; it
# also runs on a Linux host (ios-ui manual section 3.2 toolchain) with a small
# L10n stub instead of the Combine-based Localization.swift.
#
#   bash ios/app/Tests/LocalPlayTests/run.sh
#   SWIFTC=/path/to/swiftc bash ios/app/Tests/LocalPlayTests/run.sh
#
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../../.." && pwd)"
SOURCES="$ROOT/ios/app/Sources"
OUT="${TMPDIR:-/tmp}/3ds2apple-local-play-tests"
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

echo "compiling LocalPlay tests"
echo "  swiftc:  $SWIFTC"
echo "  sources: $SOURCES (LocalPlayModel, LocalPlayErrorMessage, $LOC_SOURCE)"
echo "  tests:   $DIR"

"$SWIFTC" -swift-version 5 -Onone -g -o "$OUT/local-play-tests" \
    "$SOURCES/LocalPlayModel.swift" \
    "$SOURCES/LocalPlayErrorMessage.swift" \
    "$LOC_SOURCE" \
    "$DIR/Main.swift" \
    "$DIR/TestSupport.swift" \
    "$DIR/LocalPlayTests.swift"
echo "running"
"$OUT/local-play-tests"
