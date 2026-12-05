#!/usr/bin/env bash
# Build the one-executable Windows launcher ZIP (self-contained .NET single-file).
#
# The exe embeds the ROM-free shell template, the pinned official Impactor/plumesign,
# the Bin/ tool CLIs, 3dsrecomp.exe + Darwin stubs/shim (Windows local build) and
# LICENSE/NOTICE/THIRD_PARTY. On first run it extracts them to
# %LOCALAPPDATA%\3ds2apple\distribution\<version>. The user-facing ZIP contains
# 3ds2apple-launcher.exe plus the repository licence texts (LICENSE, NOTICE,
# THIRD_PARTY.md) at the ZIP root, byte-identical to the repository files. Those
# texts ship inside both platform packages; they are never separate Release
# assets (see CONTRIBUTING.md#release-policy). The clean-run-win folder still
# holds only the exe, so the clean-folder --self-test semantics are unchanged.
#
# The official LLVM 23.1.7 toolchain (clang.exe / llvm-ar.exe / ld64.lld.exe +
# lib/clang/23/include) is staged under Bin/llvm when available (THREEDS2APPLE_LLVM_DIR,
# default build/win-toolchain/llvm or third_party/llvm-win). Only the tool executables and
# clang's resource headers are embedded; the release folder's LLVM-C/libclang/LTO/libLLDB
# DLLs and PDBs are not needed (tools import system DLLs only). It is NOT faked: without
# it the packaged launcher's Deploy page shows one actionable local-toolchain error + Retry.
#
# Data location (task-39): the packaged exe keeps its workspace and extracts the payload
# into <exe-dir>/3ds2apple-data when that folder is writable, and falls back to
# %LOCALAPPDATA%/3ds2apple only for a read-only launcher folder. The clean-folder self-test
# below verifies the portable extraction on the Linux host.
#
# Output defaults to the repo's own git-ignored out/launchers/ (never temp_transfer).
#
# Usage: tools/prepare-dist-singlefile.sh [output-dir]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WINDOWS_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$WINDOWS_ROOT/../.." && pwd)"
# Canonical pinned ROM-free shell template (single copy for every platform build).
SHELL_DIR="${THREEDS2APPLE_SHELL_DIR:-$REPO_ROOT/out/shell}"
OUTPUT_ROOT="$REPO_ROOT/out/launchers"
if [ "$#" -ge 1 ]; then OUTPUT_ROOT="$1"; fi
mkdir -p "$OUTPUT_ROOT"
VERSION="$(awk -F'[<>]' '/<Version>/{print $3; exit}' "$WINDOWS_ROOT/Directory.Build.props")"
if [ -z "$VERSION" ]; then VERSION="0.2.1"; fi
EXE_NAME="3ds2apple-launcher.exe"
PUBLISH_DIR="$OUTPUT_ROOT/publish-win-x64"
ZIP_PATH="$OUTPUT_ROOT/3ds2apple-windows-single-$VERSION.zip"

if [ -z "${DOTNET_ROOT:-}" ]; then DOTNET_ROOT="$HOME/.dotnet10"; fi
export DOTNET_ROOT
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1

echo "[single] 3ds2apple Windows launcher $VERSION -> $ZIP_PATH"

# 1. Base shell template (ROM-free; macOS build product, never committed).
if [ ! -f "$SHELL_DIR/manifest.json" ] || [ ! -f "$SHELL_DIR/3ds2apple-shell.ipa" ]; then
  echo "error: $SHELL_DIR/{manifest.json,3ds2apple-shell.ipa} is required (single pinned shell template)." >&2
  exit 2
fi
SHELL_SHA="$(sha256sum "$SHELL_DIR/3ds2apple-shell.ipa" | cut -d" " -f1)"
PINNED_SHA="$(grep -o '[0-9a-f]\{64\}' "$SHELL_DIR/manifest.json" | head -1)"
if [ -n "$PINNED_SHA" ] && [ "$SHELL_SHA" != "$PINNED_SHA" ]; then
  echo "error: shell IPA SHA-256 $SHELL_SHA does not match shell/manifest.json ($PINNED_SHA)." >&2
  exit 2
fi
echo "[single] shell template verified ($SHELL_SHA)"
# The Core project embeds Shell/ from launcher/windows/shell (the historical
# staging path). The repository now keeps the single canonical template in
# out/shell, so stage it here before publish; otherwise a cleaned checkout would
# silently embed a payload without Shell (0.5.0-beta1 host clean-folder self-test
# caught exactly that).
mkdir -p "$WINDOWS_ROOT/shell"
cp "$SHELL_DIR/manifest.json" "$WINDOWS_ROOT/shell/manifest.json"
cp "$SHELL_DIR/3ds2apple-shell.ipa" "$WINDOWS_ROOT/shell/3ds2apple-shell.ipa"
STAGED_SHELL_SHA="$(sha256sum "$WINDOWS_ROOT/shell/3ds2apple-shell.ipa" | cut -d" " -f1)"
if [ "$STAGED_SHELL_SHA" != "$SHELL_SHA" ]; then
  echo "error: staged launcher/windows/shell IPA SHA-256 $STAGED_SHELL_SHA differs from $SHELL_SHA." >&2
  exit 2
fi

# 2. Pinned official Impactor v2.7.3 + plumesign (fetch + verify when absent).
if [ ! -f "$WINDOWS_ROOT/vendor/impactor/Impactor-windows-x86_64-portable.exe" ]; then
  "$WINDOWS_ROOT/tools/fetch-impactor.sh" "$WINDOWS_ROOT/vendor/impactor"
fi

# 3. Tool CLIs: ALWAYS rebuilt from this checkout's sources, then statically
#    capability-gated. 0.2.2-beta2 shipped a stale Bin/3ds2apple-pack.exe (0.2.0)
#    whose clap parser rejected the new "builds" / "catalog --auto-launch"
#    commands, so both Library exports failed with "For more information, try
#    '--help'.". The gate below makes that class of packaging bug fatal.
CARGO="${CARGO:-cargo}"
command -v "$CARGO" >/dev/null 2>&1 || { echo "error: cargo is required to rebuild the tool CLIs" >&2; exit 2; }
if ! rustup target list --installed 2>/dev/null | grep -q '^x86_64-pc-windows-gnu$'; then
  echo "error: the x86_64-pc-windows-gnu Rust target is missing (rustup target add x86_64-pc-windows-gnu)." >&2
  exit 2
fi
command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1 || {
  echo "error: the mingw-w64 linker (x86_64-w64-mingw32-gcc) is required for the Windows CLIs." >&2
  exit 2
}
PACK_VERSION="$(awk -F'"' '/^\[workspace\.package\]/{section=1; next} section && /^version *=/{print $2; exit}' "$REPO_ROOT/builder/Cargo.toml")"
DEV_PUSH_VERSION="$(awk -F'"' '/^version *=/{print $2; exit}' "$REPO_ROOT/tools/devpush/Cargo.toml")"
if [ -z "$PACK_VERSION" ] || [ -z "$DEV_PUSH_VERSION" ]; then
  echo "error: could not read the builder/devpush versions from their Cargo.toml files." >&2
  exit 2
fi
# Source capability gate: the builder must still expose the commands the launcher
# calls; a source regression is refused before compiling.
grep -q 'Builds {' "$REPO_ROOT/builder/pack/src/main.rs" \
  || { echo "error: builder/pack/src/main.rs has no 'builds' subcommand (launcher exports need it)." >&2; exit 2; }
grep -q 'Dlc {' "$REPO_ROOT/builder/pack/src/main.rs" \
  || { echo "error: builder/pack/src/main.rs has no 'dlc' subcommand (launcher DLC import needs it)." >&2; exit 2; }
grep -q 'Update {' "$REPO_ROOT/builder/pack/src/main.rs" \
  || { echo "error: builder/pack/src/main.rs has no 'update' subcommand (launcher update import needs it)." >&2; exit 2; }
grep -rq 'auto_launch' "$REPO_ROOT/builder/pack/src" \
  || { echo "error: builder/pack has no catalog --auto-launch option (single-game IPA export needs it)." >&2; exit 2; }

echo "[single] rebuilding tool CLIs from source: 3ds2apple-pack $PACK_VERSION, devpush $DEV_PUSH_VERSION (target x86_64-pc-windows-gnu)"
( cd "$REPO_ROOT/builder" && "$CARGO" build --release -p builder-pack --target x86_64-pc-windows-gnu ) \
  || { echo "error: could not build 3ds2apple-pack for x86_64-pc-windows-gnu." >&2; exit 2; }
( cd "$REPO_ROOT/tools/devpush" && "$CARGO" build --release --target x86_64-pc-windows-gnu ) \
  || { echo "error: could not build devpush for x86_64-pc-windows-gnu." >&2; exit 2; }
PACK_EXE="$REPO_ROOT/builder/target/x86_64-pc-windows-gnu/release/3ds2apple-pack.exe"
DEV_PUSH_EXE="$REPO_ROOT/tools/devpush/target/x86_64-pc-windows-gnu/release/devpush.exe"
[ -f "$PACK_EXE" ] || { echo "error: $PACK_EXE was not produced." >&2; exit 2; }
[ -f "$DEV_PUSH_EXE" ] || { echo "error: $DEV_PUSH_EXE was not produced." >&2; exit 2; }
mkdir -p "$WINDOWS_ROOT/Bin"
cp "$PACK_EXE" "$WINDOWS_ROOT/Bin/3ds2apple-pack.exe"
cp "$DEV_PUSH_EXE" "$WINDOWS_ROOT/Bin/devpush.exe"
DEV_PUSH_STRINGS="$(strings -a "$WINDOWS_ROOT/Bin/devpush.exe" || true)"
[[ "$DEV_PUSH_STRINGS" == *"devpush"* ]] \
  || { echo "error: Bin/devpush.exe is not the devpush CLI." >&2; exit 2; }
[[ "$DEV_PUSH_STRINGS" == *"$DEV_PUSH_VERSION"* ]] \
  || { echo "error: Bin/devpush.exe does not embed the current devpush version $DEV_PUSH_VERSION (stale CLI)." >&2; exit 2; }
[[ "$DEV_PUSH_STRINGS" == *"capabilities"* ]] \
  || { echo "error: Bin/devpush.exe has no capabilities contract command (stale CLI)." >&2; exit 2; }
echo "[single] devpush CLI verified: version $DEV_PUSH_VERSION, capabilities present ($(sha256sum "$WINDOWS_ROOT/Bin/devpush.exe" | cut -d' ' -f1 | cut -c1-16)…)"

# Static capability/version gate: the Windows PE cannot run on this Linux host, so
# verify its embedded clap command/flag literals and version string instead.
PACK_STRINGS="$(strings -a "$WINDOWS_ROOT/Bin/3ds2apple-pack.exe" || true)"
# Substring checks without a pipe: set -o pipefail + grep -q on a huge string
# triggers SIGPIPE on echo and would fail the gate spuriously.
[[ "$PACK_STRINGS" == *"3ds2apple-pack"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe is not the 3ds2apple-pack CLI." >&2; exit 2; }
[[ "$PACK_STRINGS" == *"$PACK_VERSION"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe does not embed the current builder version $PACK_VERSION." >&2; exit 2; }
PACK_STRINGS_LOWER="${PACK_STRINGS,,}"
[[ "$PACK_STRINGS" == *"builds"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe has no 'builds' subcommand (stale CLI; exports would fail)." >&2; exit 2; }
[[ "$PACK_STRINGS_LOWER" == *"auto-launch"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe has no 'catalog --auto-launch' option (stale CLI; IPA export would fail)." >&2; exit 2; }
[[ "$PACK_STRINGS_LOWER" == *"dlc"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe has no 'dlc' subcommand (stale CLI; DLC import would fail)." >&2; exit 2; }
[[ "$PACK_STRINGS_LOWER" == *"update"* ]] \
  || { echo "error: Bin/3ds2apple-pack.exe has no 'update' subcommand (stale CLI; game-update import would fail)." >&2; exit 2; }
echo "[single] pack CLI verified: version $PACK_VERSION, builds + catalog --auto-launch + dlc/update present ($(sha256sum "$WINDOWS_ROOT/Bin/3ds2apple-pack.exe" | cut -d' ' -f1 | cut -c1-16)…)"

# 3b. Windows local-build payload: 3dsrecomp.exe (built from the pinned upstream).
if [ ! -f "$WINDOWS_ROOT/Bin/3dsrecomp.exe" ]; then
  for candidate in \
    "$REPO_ROOT/third_party/3dsrecomp/target/x86_64-pc-windows-gnu/release/3dsrecomp.exe" \
    "$REPO_ROOT/third_party/3dsrecomp/target/release/3dsrecomp.exe"; do
    if [ -f "$candidate" ]; then
      cp "$candidate" "$WINDOWS_ROOT/Bin/3dsrecomp.exe"
      break
    fi
  done
fi
if [ -f "$WINDOWS_ROOT/Bin/3dsrecomp.exe" ]; then
  echo "[single] 3dsrecomp.exe staged ($(sha256sum "$WINDOWS_ROOT/Bin/3dsrecomp.exe" | cut -d' ' -f1 | cut -c1-16)…)"
else
  echo "[single] WARN: Bin/3dsrecomp.exe is missing; the packaged launcher will show one actionable local-toolchain error on Deploy"
fi

# 3b2. Windows generated-C object-cache compiler driver (3ds2apple-cc).
# 3dsrecomp invokes it as CC (default and advanced builds); it runs the real
# clang on a miss and copies the cached arm64 object on a hit. Self-contained
# .NET 10 single-file R2R: users do not need a .NET runtime installed, and the
# ReadyToRun images keep the cold-build start-up overhead under ~2%.
HELPER_PROJECT="$WINDOWS_ROOT/src/ThreeDsTwoApple.Cc/ThreeDsTwoApple.Cc.csproj"
HELPER_PUBLISH="$OUTPUT_ROOT/publish-win-cc"
HELPER_EXE="$HELPER_PUBLISH/3ds2apple-cc.exe"
echo "[single] building 3ds2apple-cc helper from source"
"$DOTNET_ROOT/dotnet" run --project "$HELPER_PROJECT" -c Release -- --self-test > "$OUTPUT_ROOT/cc-helper-self-test.log" 2>&1   || { echo "error: 3ds2apple-cc helper self-test failed (see $OUTPUT_ROOT/cc-helper-self-test.log)" >&2; exit 2; }
cat "$OUTPUT_ROOT/cc-helper-self-test.log"
rm -rf "$HELPER_PUBLISH"
"$DOTNET_ROOT/dotnet" publish "$HELPER_PROJECT" -c Release -r win-x64 --self-contained true -o "$HELPER_PUBLISH" \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:PublishReadyToRun=true -p:PublishTrimmed=true -p:EnableCompressionInSingleFile=false \
  -p:DebugType=None -p:DebugSymbols=false --nologo \
  || { echo "error: could not publish the 3ds2apple-cc helper for win-x64" >&2; exit 2; }
[ -f "$HELPER_EXE" ] || { echo "error: 3ds2apple-cc.exe was not produced at $HELPER_EXE" >&2; exit 2; }
HELPER_BYTES="$(stat -c%s "$HELPER_EXE" 2>/dev/null || stat -f%z "$HELPER_EXE")"
if [ "$HELPER_BYTES" -lt 1000000 ]; then
  echo "error: 3ds2apple-cc.exe is unexpectedly small ($HELPER_BYTES bytes); single-file publish likely failed" >&2
  exit 2
fi
HELPER_MAGIC="$(head -c2 "$HELPER_EXE" | od -An -tx1 | tr -d ' \n')"
if [ "$HELPER_MAGIC" != "4d5a" ]; then
  echo "error: 3ds2apple-cc.exe is not a Windows PE (magic $HELPER_MAGIC)" >&2
  exit 2
fi
# .NET metadata/user strings are UTF-16LE; scan both encodings.
HELPER_STRINGS="$( { strings -a "$HELPER_EXE"; strings -a -el "$HELPER_EXE"; } || true)"
[[ "$HELPER_STRINGS" == *"3ds2apple-cc"* ]] \
  || { echo "error: 3ds2apple-cc.exe does not carry the 3ds2apple-cc identity/version banner" >&2; exit 2; }
[[ "$HELPER_STRINGS" == *"cc-cache-v1"* ]] \
  || { echo "error: 3ds2apple-cc.exe does not embed the object-cache schema (stale/empty helper)" >&2; exit 2; }
[[ "$HELPER_STRINGS" == *"self-test"* ]] \
  || { echo "error: 3ds2apple-cc.exe does not expose the self-test capability gate" >&2; exit 2; }
cp "$HELPER_EXE" "$WINDOWS_ROOT/Bin/3ds2apple-cc.exe"
echo "[single] 3ds2apple-cc staged under Bin ($HELPER_BYTES bytes, self-test OK, PE+capacity gate passed)"

# 3c. Optional official LLVM 23.1.7 toolchain (real local GamePack compile).
LLVM_SOURCE="${THREEDS2APPLE_LLVM_DIR:-$REPO_ROOT/build/win-toolchain/llvm}"
if [ -d "$LLVM_SOURCE/lib/clang" ] && [ -f "$LLVM_SOURCE/bin/clang.exe" ]; then
  LLVM_STAGE="$WINDOWS_ROOT/Bin/llvm"
  rm -rf "$LLVM_STAGE"
  mkdir -p "$LLVM_STAGE/bin" "$LLVM_STAGE/lib/clang"
  # Only the tools the launcher's local build actually invokes: clang,
  # llvm-ar and ld64.lld. llvm-nm/llvm-objdump were only used by the Bash
  # dev-time validation fallback (tools/winbuild/build-gamepack.sh); the
  # packaged launcher validates Mach-O in C# (GamePackInspector), so they are
  # no longer embedded (saves ~43 MB of payload).
  for tool in clang.exe llvm-ar.exe ld64.lld.exe; do
    if [ -f "$LLVM_SOURCE/bin/$tool" ]; then cp "$LLVM_SOURCE/bin/$tool" "$LLVM_STAGE/bin/"; fi
  done
  # The official Windows tools link only against system DLLs (verified with objdump
  # imports); the 300+ MB of LLVM-C/libclang/LTO/libLLDB DLLs and PDBs in the release
  # folder are NOT needed by clang/ld64.lld/llvm-ar and are deliberately not embedded.
  # The clang resource headers 3dsrecomp's generated C needs (-isystem).
  for clang_dir in "$LLVM_SOURCE"/lib/clang/*/; do
    version="$(basename "$clang_dir")"
    if [ -d "${clang_dir}include" ]; then
      mkdir -p "$LLVM_STAGE/lib/clang/$version/include"
      cp -a "${clang_dir}include/." "$LLVM_STAGE/lib/clang/$version/include/"
    fi
  done
  for notice in LICENSE.TXT LICENSE.txt; do
    if [ -f "$LLVM_SOURCE/$notice" ]; then cp "$LLVM_SOURCE/$notice" "$LLVM_STAGE/LICENSE.TXT"; fi
  done
  echo "[single] LLVM staged under Bin/llvm ($(du -sh "$LLVM_STAGE" | cut -f1))"
else
  echo "[single] WARN: official LLVM 23.1.7 not found at $LLVM_SOURCE; packaging without it (Deploy shows one actionable local-toolchain error; set THREEDS2APPLE_LLVM_DIR to stage it)"
fi

# Strip debug symbols from the project-built PE tools before embedding. The
# pinned 3dsrecomp release profile keeps debug = 1 (~12 MB of DWARF); the
# launcher never uses it. Official LLVM (already stripped) and Impactor binaries
# are left byte-identical to their upstream releases.
strip_pe_debug() {
  local file=$1 strip=""
  if command -v llvm-strip >/dev/null 2>&1; then
    strip="$(command -v llvm-strip)"
  elif command -v llvm-strip-23 >/dev/null 2>&1; then
    strip="$(command -v llvm-strip-23)"
  fi
  if [ -z "$strip" ]; then
    echo "[single] WARN: llvm-strip not found; keeping debug symbols in $(basename "$file")" >&2
    return 0
  fi
  if "$strip" --strip-all "$file" 2>/dev/null; then
    echo "[single] stripped debug symbols from $(basename "$file") ($(stat -c%s "$file" 2>/dev/null || stat -f%z "$file") bytes)"
  else
    echo "[single] WARN: llvm-strip failed on $(basename "$file"); keeping it unchanged" >&2
  fi
}
if [ -f "$WINDOWS_ROOT/Bin/3dsrecomp.exe" ]; then
  strip_pe_debug "$WINDOWS_ROOT/Bin/3dsrecomp.exe"
fi

echo "[single] Bin tools: $(ls "$WINDOWS_ROOT/Bin" | tr '\n' ' ')"

# 4. Single-file self-contained Windows publish (Release embeds the payload).
rm -rf "$PUBLISH_DIR"
mkdir -p "$PUBLISH_DIR"
dotnet publish "$WINDOWS_ROOT/src/Launcher.Desktop/ThreeDsTwoApple.Launcher.Desktop.csproj" \
  -c Release -r win-x64 --self-contained true -o "$PUBLISH_DIR" \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:EnableCompressionInSingleFile=true -p:DebugType=None -p:DebugSymbols=false \
  --nologo

# Only the executable stays in the release folder.
find "$PUBLISH_DIR" -mindepth 1 -maxdepth 1 ! -name "$EXE_NAME" -exec rm -rf {} +

# 5. ZIP = the exe + the repository licence texts at the ZIP root. Both shipped
#    packages carry LICENSE/NOTICE/THIRD_PARTY.md inside the archive (the GitHub
#    Release carries three platform packages; the texts are never separate uploads),
#    and each text inside the archive must be byte-identical to the repository
#    file. scripts/release/verify-release.sh enforces the same rules.
LICENSE_TEXTS=(LICENSE NOTICE THIRD_PARTY.md)
for text in "${LICENSE_TEXTS[@]}"; do
  if [ ! -f "$REPO_ROOT/$text" ]; then
    echo "error: repository licence text is missing: $REPO_ROOT/$text" >&2
    exit 2
  fi
done
rm -f "$ZIP_PATH"
(cd "$PUBLISH_DIR" && zip -j -q "$ZIP_PATH" "$EXE_NAME")
(cd "$REPO_ROOT" && zip -q -j "$ZIP_PATH" "${LICENSE_TEXTS[@]}")
# Positive/negative gate: the archive is exactly the exe + the three texts (no
# directories, nothing else) and the texts match the repository bytes.
ZIP_ENTRIES="$(unzip -Z1 "$ZIP_PATH" | LC_ALL=C sort)"
EXPECTED_ENTRIES="$(printf '%s\n' "$EXE_NAME" "${LICENSE_TEXTS[@]}" | LC_ALL=C sort)"
if [ "$ZIP_ENTRIES" != "$EXPECTED_ENTRIES" ]; then
  echo "error: unexpected entries in $ZIP_PATH (expected $EXE_NAME + LICENSE + NOTICE + THIRD_PARTY.md):" >&2
  printf '%s\n' "$ZIP_ENTRIES" >&2
  exit 1
fi
for text in "${LICENSE_TEXTS[@]}"; do
  ZIP_TEXT_SHA="$(unzip -p "$ZIP_PATH" "$text" | sha256sum | cut -d' ' -f1)"
  REPO_TEXT_SHA="$(sha256sum "$REPO_ROOT/$text" | cut -d' ' -f1)"
  if [ "$ZIP_TEXT_SHA" != "$REPO_TEXT_SHA" ]; then
    echo "error: $text in $ZIP_PATH ($ZIP_TEXT_SHA) differs from the repository file ($REPO_TEXT_SHA)" >&2
    exit 1
  fi
done
echo "[single] zip entries: $EXE_NAME + LICENSE + NOTICE + THIRD_PARTY.md (licence texts byte-identical to the repository)"
echo "[single] zip: $ZIP_PATH"
unzip -l "$ZIP_PATH"
sha256sum "$ZIP_PATH" "$PUBLISH_DIR/$EXE_NAME" | tee "$OUTPUT_ROOT/SHA256SUMS-single.txt"

# 6. Clean-folder staging for the Windows exe (acceptance: run --self-test there).
CLEAN_DIR="$OUTPUT_ROOT/clean-run-win"
rm -rf "$CLEAN_DIR"
mkdir -p "$CLEAN_DIR"
cp "$PUBLISH_DIR/$EXE_NAME" "$CLEAN_DIR/"
echo "[single] clean folder: $CLEAN_DIR"
echo "[single] Windows acceptance: cd $CLEAN_DIR && $EXE_NAME --self-test"

# 7. Linux-host clean-folder self-test of the SAME embedded payload (WSL/CI cannot run
#    the Windows PE). Publish a framework-dependent single-file Linux executable,
#    copy it alone into a clean folder and run --self-test with an isolated HOME so the
#    first-run payload extraction into LOCALAPPDATA is exercised for real.
if command -v dotnet >/dev/null 2>&1; then
  LINUX_PUBLISH="$OUTPUT_ROOT/self-test-linux-x64"
  rm -rf "$LINUX_PUBLISH"
  dotnet publish "$WINDOWS_ROOT/src/Launcher.Desktop/ThreeDsTwoApple.Launcher.Desktop.csproj" \
    -c Release -r linux-x64 --self-contained false -o "$LINUX_PUBLISH" \
    -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=false \
    -p:DebugType=None -p:DebugSymbols=false --nologo
  CLEAN_LINUX="$OUTPUT_ROOT/clean-run-linux"
  rm -rf "$CLEAN_LINUX"
  mkdir -p "$CLEAN_LINUX/home"
  cp "$LINUX_PUBLISH/3ds2apple-launcher" "$CLEAN_LINUX/"
  # The clean-run executable is a Linux publish of the Windows Desktop project: its embedded
  # payload is the Windows payload (Bin/*.exe, plumesign-windows), so the Linux release-payload
  # check cannot be satisfied from the embedded files. Point the self-test at the real staged
  # Linux payload when available (strict payload check); otherwise SelfTest reports the
  # Windows payload as a cross-platform WARN and does not fail the packaging gate.
  CLEAN_DIST=""
  if [ -x "$OUTPUT_ROOT/3ds2apple-launcher-linux-x64/Bin/3ds2apple-pack" ] \
     && [ -f "$OUTPUT_ROOT/3ds2apple-launcher-linux-x64/ThirdParty/Impactor/plumesign-linux-x86_64" ]; then
    CLEAN_DIST="$OUTPUT_ROOT/3ds2apple-launcher-linux-x64"
    echo "[single] clean-folder self-test: Linux release payload staged at $CLEAN_DIST (strict payload check)"
  else
    echo "[single] clean-folder self-test: no Linux release payload staged; the extracted Windows payload is checked as cross-platform WARN"
  fi
  ( cd "$CLEAN_LINUX" && THREEDS2APPLE_DIST="${CLEAN_DIST:-}" HOME="$CLEAN_LINUX/home" XDG_DATA_HOME="$CLEAN_LINUX/home/.local/share" \
      DOTNET_CLI_TELEMETRY_OPTOUT=1 ./3ds2apple-launcher --self-test > self-test.log 2>&1 ) || true
  echo "----- clean-folder self-test (payload extraction, Linux host) -----"
  tail -45 "$CLEAN_LINUX/self-test.log"
  if grep -q "SELF-TEST OK" "$CLEAN_LINUX/self-test.log"; then
    echo "[single] clean-folder self-test PASS ($CLEAN_LINUX/self-test.log)"
  else
    echo "[single] clean-folder self-test FAIL ($CLEAN_LINUX/self-test.log)" >&2
    exit 1
  fi
else
  echo "[single] WARN: dotnet not on PATH; skipped the Linux clean-folder self-test"
fi
