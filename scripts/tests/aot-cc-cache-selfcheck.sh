#!/usr/bin/env bash
# aot-cc-cache-selfcheck.sh - Linux fake-clang checks for the macOS local-AOT
# generated-C object cache (0.3.5 M2, task-29). No Xcode, no ROM, no macOS:
# it exercises the shared wrapper/prune helpers from scripts/lib/aot-common.sh.
#
# Usage: scripts/tests/aot-cc-cache-selfcheck.sh
# Exit: 0 when every check passes, 1 otherwise.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOT="$(cd "${SCRIPTS_DIR}/.." && pwd)"
AOT_LOG_PREFIX="aot-cc-selfcheck"
# shellcheck source=../lib/aot-common.sh
source "${SCRIPTS_DIR}/lib/aot-common.sh"

CHECKS=0
FAILURES=0
pass() { CHECKS=$((CHECKS + 1)); printf '  ok   %s\n' "$1"; }
fail() { CHECKS=$((CHECKS + 1)); FAILURES=$((FAILURES + 1)); printf '  FAIL %s\n' "$1" >&2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/aot-cc-selfcheck.XXXXXX")"
cleanup() {
  if [[ -d "$WORK" ]]; then
    chmod -R u+rwX "$WORK" 2>/dev/null || true
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT

CODE="$WORK/code"
CACHE="$WORK/cache"
OUT="$WORK/out dir"
mkdir -p "$CODE" "$CACHE" "$OUT"
printf 'int f(void) { return 1; }\n' > "$CODE/code000.c"
printf '#pragma once\n' > "$CODE/recomp.h"

FAKE_CLANG="$WORK/fake clang"
cat > "$FAKE_CLANG" <<'FAKE'
#!/bin/sh
out=
previous=
for argument in "$@"; do
  if [ "$previous" = "-o" ]; then out="$argument"; fi
  previous="$argument"
done
[ -n "$out" ] || exit 3
printf 'compile\n' >> "$FAKE_LOG"
printf 'object-bytes\n' > "$out"
FAKE
chmod +x "$FAKE_CLANG"
COMPILE_LOG="$WORK/compiles.log"
: > "$COMPILE_LOG"
export FAKE_LOG="$COMPILE_LOG"

CLANG_SHA="$(aot_sha256 "$FAKE_CLANG")"
WRAPPER="$WORK/wrapper.sh"
TARGET_FLAGS="-target arm64-apple-ios16.0 -isysroot /fake/sdk"
if aot_write_cc_cache_wrapper "$WRAPPER" "$CACHE" "$FAKE_CLANG" "$CLANG_SHA" "sdk-identity" "flags-block" "$TARGET_FLAGS"; then
  pass "wrapper generation"
else
  fail "wrapper generation"
fi

run_wrapper() {
  local output="$1"
  shift
  THREEDS2APPLE_CC_CACHE_DIR="$CACHE" "$WRAPPER" "$@" -o "$output"
}
args_common=(-O2 -fPIC -I "$CODE" -c "$CODE/code000.c")

if run_wrapper "$OUT/first.o" "${args_common[@]}"; then
  pass "first wrapper run (miss)"
else
  fail "first wrapper run (miss)"
fi
run_wrapper "$OUT/second object.o" -fPIC -O2 -I "$CODE" -c "$CODE/code000.c" || true
if [[ "$(cat "$COMPILE_LOG" | wc -l)" -eq 1 && -f "$OUT/second object.o" ]]; then
  pass "second run hits cache (different output path and flag order)"
else
  fail "second run hits cache (different output path and flag order)"
fi
if [[ "$(aot_cc_cache_stats "$CACHE")" = "1 1" ]]; then
  pass "stats.log hit/miss counters"
else
  fail "stats.log hit/miss counters ($(aot_cc_cache_stats "$CACHE"))"
fi

# Snapshot the cached objects before the header rewrite: after the next compile
# the new current-key object is exactly the one that was not present here (set
# difference is timestamp/readdir-order independent).
CACHE_OBJECTS_BEFORE="$(find "$CACHE" -maxdepth 1 -type f -name '*.o' -print | LC_ALL=C sort)"
printf '#pragma once\n// changed\n' > "$CODE/recomp.h"
run_wrapper "$OUT/third.o" "${args_common[@]}" || true
if [[ "$(cat "$COMPILE_LOG" | wc -l)" -eq 2 ]]; then
  pass "header content change invalidates the cache"
else
  fail "header content change invalidates the cache"
fi

THREEDS2APPLE_CC_CACHE=0 THREEDS2APPLE_CC_CACHE_DIR="$CACHE" "$WRAPPER" "${args_common[@]}" -o "$OUT/disabled.o" || true
if [[ "$(cat "$COMPILE_LOG" | wc -l)" -eq 3 ]]; then
  pass "THREEDS2APPLE_CC_CACHE=0 bypasses the cache"
else
  fail "THREEDS2APPLE_CC_CACHE=0 bypasses the cache"
fi

# The header-change test leaves two cached objects (old key + current key);
# find/readdir order is undefined, and selecting the stale object made CI flaky
# (chmod 000 on the old object left the current-key object readable, the wrapper
# hit the cache and COMPILE_LOG stayed at 3 instead of 4). Select the current-key
# object as the cache entry created by the header-change compile (set difference
# vs the pre-rewrite snapshot), then drop every stale object so the choice cannot
# depend on filesystem timestamp resolution or readdir order.
CACHE_OBJECTS_AFTER="$(find "$CACHE" -maxdepth 1 -type f -name '*.o' -print | LC_ALL=C sort)"
cache_object="$(LC_ALL=C comm -13 <(printf '%s\n' "$CACHE_OBJECTS_BEFORE") <(printf '%s\n' "$CACHE_OBJECTS_AFTER") | head -n 1)"
if [[ -z "$cache_object" || ! -f "$cache_object" ]]; then
  fail "corrupt cache object selection (header-change compile produced no new cache object)"
  corrupt_checked=0
else
  while IFS= read -r stale_object; do
    [[ "$stale_object" == "$cache_object" ]] || rm -f -- "$stale_object"
  done <<< "$CACHE_OBJECTS_AFTER"
  chmod 000 "$cache_object" 2>/dev/null || true
  if [[ -r "$cache_object" ]]; then
    # root or a special filesystem ignores chmod 000: the unreadable-object
    # fallback cannot be exercised here. Say so instead of pretending it passed.
    printf '  skip corrupt/unreadable cache object fallback (chmod 000 does not make %s unreadable; root or special filesystem)\n' "$cache_object"
    corrupt_checked=0
  else
    corrupt_checked=1
    run_wrapper "$OUT/corrupt.o" "${args_common[@]}" || true
    chmod 600 "$cache_object" 2>/dev/null || true
    if [[ "$(cat "$COMPILE_LOG" | wc -l)" -eq 4 ]]; then
      pass "corrupt/unreadable cache object falls back to a real compile"
    else
      fail "corrupt/unreadable cache object falls back to a real compile"
    fi
  fi
fi

# Missing hash tooling must fall back to the compiler, not fail the build.
if [[ "${corrupt_checked:-1}" -eq 1 ]]; then
  THREEDS2APPLE_CC_CACHE_DIR="$CACHE" PATH=/nonexistent "$WRAPPER" "${args_common[@]}" -o "$OUT/nohash.o" || true
  if [[ "$(cat "$COMPILE_LOG" | wc -l)" -eq 5 ]]; then
    pass "missing shasum/sha256sum falls back to a real compile"
  else
    fail "missing shasum/sha256sum falls back to a real compile"
  fi
else
  # The corrupt check was skipped (root/special FS), so the absolute 5 is not
  # meaningful; still prove the missing-tooling path adds exactly one compile.
  before_nohash="$(cat "$COMPILE_LOG" | wc -l)"
  THREEDS2APPLE_CC_CACHE_DIR="$CACHE" PATH=/nonexistent "$WRAPPER" "${args_common[@]}" -o "$OUT/nohash.o" || true
  after_nohash="$(cat "$COMPILE_LOG" | wc -l)"
  if [[ "$after_nohash" -eq $((before_nohash + 1)) ]]; then
    pass "missing shasum/sha256sum falls back to a real compile (relative; corrupt check skipped)"
  else
    fail "missing shasum/sha256sum falls back to a real compile (expected one extra compile, $before_nohash -> $after_nohash)"
  fi
fi

# Paths with spaces (cache/output/source include dir) stay quoted correctly.
SPACED="$WORK/spaced dir"
mkdir -p "$SPACED/code"
cp "$CODE/code000.c" "$SPACED/code/code001.c"
if run_wrapper "$SPACED/out put.o" -O2 -I "$SPACED/code" -c "$SPACED/code/code001.c"; then
  pass "paths with spaces"
else
  fail "paths with spaces"
fi
if [[ -f "$SPACED/out put.o" ]]; then
  pass "spaced output object exists"
else
  fail "spaced output object exists"
fi

# Bounded LRU prune: only finished 64-hex .o files, never temp/other files.
PRUNE="$WORK/prune"
mkdir -p "$PRUNE"
make_cache_object() {
  local name="$1" bytes="$2" stamp="$3"
  head -c "$bytes" /dev/zero > "$PRUNE/$name"
  touch -t "$stamp" "$PRUNE/$name"
}
oldest="$(printf 'a%.0s' $(seq 1 64)).o"
middle="$(printf 'b%.0s' $(seq 1 64)).o"
newest="$(printf 'c%.0s' $(seq 1 64)).o"
make_cache_object "$oldest" 400000 202001010000
make_cache_object "$middle" 400000 202101010000
make_cache_object "$newest" 400000 202201010000
printf 'in progress\n' > "$PRUNE/.$(printf 'd%.0s' $(seq 1 64)).123.tmp"
printf 'unrelated\n' > "$PRUNE/not-an-object.o"
printf 'hit\n' > "$PRUNE/stats.log"
prune_result="$(aot_prune_cc_cache "$PRUNE" 1)"
removed="${prune_result%% *}"
if [[ "$removed" -eq 1 && ! -e "$PRUNE/$oldest" && -e "$PRUNE/$middle" && -e "$PRUNE/$newest" && -e "$PRUNE/not-an-object.o" && -e "$PRUNE/stats.log" ]]; then
  pass "LRU prune evicts the oldest finished object only"
else
  fail "LRU prune evicts the oldest finished object only ($prune_result)"
fi
if [[ "$(aot_prune_cc_cache "$PRUNE" 0)" = "0 0 0" ]]; then
  pass "MAX_MB=0 disables the cap/prune"
else
  fail "MAX_MB=0 disables the cap/prune"
fi

# Build-script integration: the wrapper and knobs must be wired, not dead code.
for needle in "aot_write_cc_cache_wrapper" "build/aot-cache" "THREEDS2APPLE_CC_CACHE_MAX_MB" "SERIAL_CC"; do
  if grep -q "$needle" "$SCRIPTS_DIR/build-recomp-ios.sh"; then
    pass "build-recomp-ios.sh wires $needle"
  else
    fail "build-recomp-ios.sh wires $needle"
  fi
done

printf '\naot-cc-cache-selfcheck: %s checks, %s failure(s)\n' "$CHECKS" "$FAILURES"
[[ "$FAILURES" -eq 0 ]]
