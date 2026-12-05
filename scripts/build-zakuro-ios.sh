#!/usr/bin/env bash
# Build Zakuro's 3DS runtime as an iOS arm64 static library.
#
# Must run on macOS with Xcode + Rust (aarch64-apple-ios target).
# Usage:
#   scripts/build-zakuro-ios.sh
#   ZAKURO_DIR=/path/to/zakuro scripts/build-zakuro-ios.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZAKURO_DIR="${ZAKURO_DIR:-$ROOT/third_party/zakuro}"
# Pinned upstream revision (2026-11-24, v0.2.33): upstream head 14e5786.
# The local patches in ios/zakuro-ios/patches are rebased onto exactly this
# revision, so the library build is reproducible while upstream main moves.
# Since fdf67b29 upstream added GPU texture copies (fb8388f), a tiled texture
# scaling fix (e04def4), a frame interpolation fix (b931a2f) and desktop CLI
# launch options (204a628); none change the FFI schema.
# ZAKURO_REF is for local experiments only, never for a release build.
ZAKURO_PIN="14e5786904727f8438600741e6b74b65be5e9f42"
ZAKURO_REF="${ZAKURO_REF:-$ZAKURO_PIN}"
# The host's recomp-abi crate (pinned by Zakuro's Cargo.lock) and the 3dsrecomp
# CLI scripts/build-recomp-ios.sh runs must be the same revision: recomp-abi is
# the Rust twin of the C the CLI generates, so one revision on both sides is the
# reproducible pair. Keep this equal to build-recomp-ios.sh's DEFAULT_RECOMP_REV.
RECOMP_REV="4b6de5d884b0d8bc337e16c07b84a0824e55a0e1"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This script must run on macOS with Xcode installed." >&2
  exit 1
fi

if [[ ! -d "$ZAKURO_DIR/.git" ]]; then
  if [[ -e "$ZAKURO_DIR" ]]; then
    echo "error: $ZAKURO_DIR exists but is not a git checkout; remove it (it is gitignored build state)." >&2
    exit 1
  fi
  mkdir -p "$(dirname "$ZAKURO_DIR")"
  git init -q "$ZAKURO_DIR"
  git -C "$ZAKURO_DIR" remote add origin https://github.com/fearkov/zakuro
  # `git fetch origin <sha>` is not served by every host (GitHub refuses it),
  # so fetch main alone when the pin is the tip and deepen until the pinned
  # commit is there otherwise. http.version=HTTP/1.1 survives the flaky HTTP/2
  # framing some networks show on github.com.
  git_net() { git -C "$ZAKURO_DIR" -c http.version=HTTP/1.1 "$@"; }
  if ! git_net fetch -q --depth 1 origin "$ZAKURO_REF" 2>/dev/null; then
    git_net fetch -q --depth 1 origin main || {
      echo "error: cannot fetch Zakuro from https://github.com/fearkov/zakuro" >&2
      exit 1
    }
    depth=1
    while ! git_net rev-parse --verify -q "$ZAKURO_REF^{commit}" >/dev/null 2>&1; do
      [[ "$depth" -lt 1024 ]] || break
      depth=$((depth * 2))
      git_net fetch -q --deepen "$depth" origin main || break
    done
  fi
  git_net rev-parse --verify "$ZAKURO_REF^{commit}" >/dev/null 2>&1 || {
    echo "error: cannot resolve pinned Zakuro revision $ZAKURO_REF" >&2
    exit 1
  }
  git_net checkout -q --detach "$ZAKURO_REF"
else
  have="$(git -C "$ZAKURO_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
  want="$(git -C "$ZAKURO_DIR" rev-parse --verify -q "${ZAKURO_REF}^{commit}" 2>/dev/null || true)"
  if [[ -z "$want" ]]; then
    echo "[zakuro] warning: cannot resolve $ZAKURO_REF in $ZAKURO_DIR; remove it and re-run" >&2
  elif [[ "$have" != "$want" ]]; then
    echo "[zakuro] warning: checkout is at $have, but this script pins $ZAKURO_REF" >&2
    echo "[zakuro]          remove $ZAKURO_DIR and re-run for a reproducible build" >&2
  fi
fi

# Apply the local patches (MoltenVK, GPU diagnostics, and the Luma-compatible
# 3GX plugin loader). Idempotent: an already patched checkout is left as it is,
# and a patch that no longer applies is a warning, so a locally moved checkout
# can still be used for experiments.
# One of them is a compliance change, not a runtime feature: 0011 removes
# upstream's bundled community cheat-code table from the build, and the check
# after the build fails if it is missing.
# shellcheck source=lib/zakuro-patches.sh
source "$ROOT/scripts/lib/zakuro-patches.sh"
ZAKURO_STRICT_PATCHES=1 apply_zakuro_patches "$ZAKURO_DIR"

# Apply the per-instruction hook observer after the patch stack. The pinned
# upstream file is shifted by earlier local patches, so use the exact method
# signature rather than a brittle unified-diff line number.
python3 - "$ZAKURO_DIR/crates/zakuro-core/src/lib.rs" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()
needle = "    pub fn step(&mut self, deadline: Option<u64>) -> StepOutcome {\n"
observer = (
    "        let pc = self.cpu.regs[15];\n"
    "        services::plg_ldr::note_guest_pc(self, pc);\n"
)
if "services::plg_ldr::note_guest_pc(self, pc);" in source:
    print("[3gx] System::step hook observer already present")
elif needle not in source:
    raise SystemExit("[3gx] could not locate System::step for AOT hook observer")
else:
    source = source.replace(needle, needle + observer, 1)
    path.write_text(source)
    print("[3gx] inserted System::step AOT hook observer")
PY

# Pin the host's recomp-abi (and the build-only recomp3ds crate when the lock
# has it) to the same 3dsrecomp revision the generated C comes from. A lock left
# on another revision still runs, because recomp-abi accepts every interface
# version from OLDEST_ABI (4) up, but a release build keeps one revision on both
# sides. Set ZAKURO_SYNC_RECOMP=0 to keep the lock as upstream wrote it.
if [[ "${ZAKURO_SYNC_RECOMP:-1}" == "1" && -f "$ZAKURO_DIR/Cargo.lock" ]]; then
  python3 - "$ZAKURO_DIR/Cargo.lock" "$RECOMP_REV" <<'PY'
import re
import sys
from pathlib import Path

lock = Path(sys.argv[1])
rev = sys.argv[2]
text = lock.read_text()
new, count = re.subn(r"(git\+https://github\.com/fearkov/3dsrecomp#)[0-9a-f]{40}", r"\g<1>" + rev, text)
if new != text:
    lock.write_text(new)
print(f"[zakuro] pinned recomp-abi to {rev[:12]} ({count} lock entries)")
PY
fi

python3 - "$ZAKURO_DIR" <<'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
cargo = root / "Cargo.toml"
text = cargo.read_text()

if '"crates/zakuro-ios"' not in text:
    text = text.replace('    "crates/zakuro-core",', '    "crates/zakuro-core",\n    "crates/zakuro-ios",')

# Disable the Cranelift shader JIT for iOS (no executable memory on device).
# This has to be set on the workspace dependency; per-dependency
# `default-features = false` is ignored for workspace dependencies on
# edition 2021.
text = re.sub(
    r'zakuro-gpu\s*=\s*\{\s*path\s*=\s*"crates/zakuro-gpu"\s*\}',
    'zakuro-gpu    = { path = "crates/zakuro-gpu", default-features = false }',
    text,
)
cargo.write_text(text)
print("patched workspace Cargo.toml")
PY

rm -rf "$ZAKURO_DIR/crates/zakuro-ios"
cp -R "$ROOT/ios/zakuro-ios" "$ZAKURO_DIR/crates/zakuro-ios"

rustup target add aarch64-apple-ios
cd "$ZAKURO_DIR"
cargo build -p zakuro-ios --release --target aarch64-apple-ios

mkdir -p "$ROOT/build/ios"
cp target/aarch64-apple-ios/release/libzakuro_ios.a "$ROOT/build/ios/libzakuro_ios.a"
echo "built: $ROOT/build/ios/libzakuro_ios.a"

# Compliance check: the shipped library must not carry upstream's bundled
# community cheat-code table (crates/zakuro-core/src/enhancements.txt, pulled in
# by include_str! and removed by patches/0011-remove-enhancements-data.patch).
# The table is upstream's own file in the gitignored checkout, never committed
# here, so the check reads it locally and searches the built archive for its
# lines instead of keeping a copy of them in the repository. A hit means the
# patch did not apply; that fails the build, because shipping the table is not
# acceptable. ZAKURO_SKIP_ENHANCEMENTS_CHECK=1 is for a local experiment only.
if [[ "${ZAKURO_SKIP_ENHANCEMENTS_CHECK:-0}" != "1" ]]; then
  python3 - "$ROOT/build/ios/libzakuro_ios.a" \
    "$ZAKURO_DIR/crates/zakuro-core/src/enhancements.txt" <<'PY'
import re
import sys
from pathlib import Path

library, data = Path(sys.argv[1]), Path(sys.argv[2])
if not data.is_file():
    print("[enhancements] warning: no enhancements.txt in the checkout; the data check is skipped")
    raise SystemExit(0)
lines = data.read_text(encoding="utf-8", errors="replace").splitlines()
# The long lines are the title headers, names, authors and code lines; the
# file's own short prose is not unique and is skipped.
needles = [
    line.strip().encode()
    for line in lines
    if len(line.strip()) >= 16 and not line.lstrip().startswith("#")
]
if not needles:
    print("[enhancements] warning: no checkable line in enhancements.txt; the data check is skipped")
    raise SystemExit(0)
blob = library.read_bytes()
needle = re.compile(b"|".join(re.escape(line) for line in needles))
if needle.search(blob):
    print("[enhancements] error: the built library carries upstream's bundled community code table;", file=sys.stderr)
    print("[enhancements]        patches/0011-remove-enhancements-data.patch did not apply.", file=sys.stderr)
    raise SystemExit(1)
print(f"[enhancements] {len(needles)} lines of upstream's bundled code table are not in the library")
PY
fi
