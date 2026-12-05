#!/usr/bin/env bash
# Build the 3ds2apple Linux launcher (0.2.3 P0/P3).
#
#   ./launcher/linux/build-linux.sh [--payload] [--local-aot] [--tar] [--output <dir>]
#                                   [--shell-dir <dir>] [--pack-bin <file>]
#                                   [--devpush-bin <file>] [--plumesign <file>]
#                                   [--llvm-dir <bin dir>] [--recompiler-bin <file>]
#                                   [--skip-publish] [--skip-tool-build]
#
# Publishes the shared Avalonia launcher for linux-x64 into a self-contained
# folder and copies the repository licence texts next to it. With --payload it also
# stages the runtime payload used by the installed launcher:
#   Shell/                         ROM-free shell template IPA + manifest (macOS build)
#   ThirdParty/Impactor/           verified official plumesign-linux-x86_64 + PINS/licences
#   Bin/3ds2apple-pack             Linux pack CLI (builder/pack)
#   Bin/devpush                    Linux device bridge (tools/devpush)
#   licenses/                      LICENSE, NOTICE, THIRD_PARTY.md
# With --local-aot it also stages the Linux local-AOT toolchain used by the
# launcher's Deploy/Build button (3dsrecomp + LLVM clang/llvm-ar/ld64.lld subset +
# Darwin stubs/shim/include). --skip-publish reuses an already-published $OUTPUT
# folder (used when assembling the payload on a machine without .NET); a
# stale-publish guard then compares the version embedded in the staged launcher
# bundle with launcher/windows/Directory.Build.props and fails when they differ
# (the published 0.3.0 Linux tar carried a 0.2.2-beta6 launcher this way).
# It never embeds ROMs, IPAs, keys or game data in the git tree; binaries stay in
# the git-ignored output folder.
#
# With --payload the tool CLIs are REBUILT from this checkout by default
# (3ds2apple-pack: cargo build --release -p builder-pack --locked; devpush:
# cargo build --release --locked) and capability/version-gated before staging:
# the pack --help must expose dlc/update/builds/auto-launch. This is the stale
# 0.4.1 regression guard: a stale builder/target binary without "dlc" (QA saw
# one in the 0.4.1 Linux tar) is refused instead of shipped. Passing --pack-bin/
# --devpush-bin, or --skip-tool-build, is the explicit opt-out for dev builds.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUTPUT="$REPO/out/launchers/3ds2apple-launcher-linux-x64"
MAKE_TAR=0
MAKE_PAYLOAD=0
SHELL_DIR="${THREEDS2APPLE_SHELL_DIR:-$REPO/out/shell}"
PACK_BIN="${THREEDS2APPLE_PACK_BIN:-$REPO/builder/target/release/3ds2apple-pack}"
DEVPUSH_BIN="${THREEDS2APPLE_DEVPUSH_BIN:-$REPO/tools/devpush/target/release/devpush}"
PACK_BIN_EXPLICIT=0
DEVPUSH_BIN_EXPLICIT=0
SKIP_TOOL_BUILD="${THREEDS2APPLE_SKIP_TOOL_BUILD:-0}"
CARGO="${CARGO:-cargo}"
PLUMESIGN="${THREEDS2APPLE_PLUMESIGN_BIN:-$REPO/launcher/linux/vendor/plumesign-linux-x86_64}"
MAKE_LOCAL_AOT=0
SKIP_PUBLISH=0
LLVM_DIR="${WINBUILD_LLVM_DIR:-}"
RECOMPILER_BIN="${THREEDS2APPLE_RECOMP:-$REPO/third_party/3dsrecomp/target/release/3dsrecomp}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --payload) MAKE_PAYLOAD=1; shift ;;
    --local-aot) MAKE_LOCAL_AOT=1; shift ;;
    --skip-publish) SKIP_PUBLISH=1; shift ;;
    --tar) MAKE_TAR=1; shift ;;
    --output) OUTPUT="$2"; shift 2 ;;
    --shell-dir) SHELL_DIR="$2"; shift 2 ;;
    --pack-bin) PACK_BIN="$2"; PACK_BIN_EXPLICIT=1; shift 2 ;;
    --devpush-bin) DEVPUSH_BIN="$2"; DEVPUSH_BIN_EXPLICIT=1; shift 2 ;;
    --skip-tool-build) SKIP_TOOL_BUILD=1; shift ;;
    --plumesign) PLUMESIGN="$2"; shift 2 ;;
    --llvm-dir) LLVM_DIR="$2"; shift 2 ;;
    --recompiler-bin) RECOMPILER_BIN="$2"; shift 2 ;;
    -h|--help) sed -n '2,36p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# launcher_bundle_versions FILE - print the "3ds2apple-launcher/<ver>" deps.json
# project keys embedded in the .NET single-file launcher bundle (plain UTF-8;
# read-only, nothing is extracted or executed). A version mismatch here is what
# the stale-publish guard below rejects.
launcher_bundle_versions() {
  LC_ALL=C grep -a -o '"3ds2apple-launcher/[^"]*"' "$1" 2>/dev/null | LC_ALL=C sort -u || true
}

# expected_launcher_version - Version property shared by every launcher package
# (launcher/windows/Directory.Build.props is the single source of truth).
expected_launcher_version() {
  local props="$REPO/launcher/windows/Directory.Build.props"
  [ -f "$props" ] || return 1
  sed -n 's:.*<Version>\([^<]*\)</Version>.*:\1:p' "$props" | head -n 1
}

# builder_workspace_version - single source of truth for the pack CLI version.
builder_workspace_version() {
  awk -F'"' '/^\[workspace\.package\]/{section=1; next} section && /^version *=/{print $2; exit}' \
    "$REPO/builder/Cargo.toml"
}

# devpush_version - version compiled into the device bridge.
devpush_version() {
  awk -F'"' '/^version *=/{print $2; exit}' "$REPO/tools/devpush/Cargo.toml"
}

# validate_pack_cli FILE - fail-fast capability/version gate for the staged pack
# CLI. Regression guard for the 0.4.1 Linux tar that shipped a stale
# 3ds2apple-pack without the dlc subcommand (Linux users could not import DLC).
validate_pack_cli() {
  local path="$1" expected version help capability
  if [ ! -f "$path" ]; then
    echo "error: 3ds2apple-pack is missing: $path" >&2
    echo "       rebuild it: (cd builder && cargo build --release -p builder-pack --locked)" >&2
    return 1
  fi
  if [ ! -x "$path" ]; then
    echo "error: 3ds2apple-pack is not executable: $path" >&2
    return 1
  fi
  expected="$(builder_workspace_version)"
  if [ -z "$expected" ]; then
    echo "error: cannot read the builder workspace version from builder/Cargo.toml." >&2
    return 1
  fi
  version="$("$path" --version 2>&1 || true)"
  case "$version" in
    *"3ds2apple-pack"*"$expected"*) ;;
    *)
      echo "error: $path reports '$version', expected 3ds2apple-pack $expected (stale CLI)." >&2
      echo "       rebuild it: (cd builder && cargo build --release -p builder-pack --locked)" >&2
      return 1
      ;;
  esac
  help="$("$path" --help 2>&1 || true)"
  for capability in dlc update builds; do
    case "$help" in
      *"$capability"*) ;;
      *)
        echo "error: $path --help has no '$capability' capability (stale 3ds2apple-pack)." >&2
        echo "       DLC/update/export would fail for Linux users; rebuild with:" >&2
        echo "       (cd builder && cargo build --release -p builder-pack --locked)" >&2
        return 1
        ;;
    esac
  done
  catalog_help="$("$path" catalog --help 2>&1 || true)"
  case "$catalog_help" in
    *auto-launch*) ;;
    *)
      echo "error: $path catalog --help has no 'auto-launch' option (stale 3ds2apple-pack; single-game IPA export would fail)." >&2
      echo "       rebuild it: (cd builder && cargo build --release -p builder-pack --locked)" >&2
      return 1
      ;;
  esac
  return 0
}

# validate_devpush_cli FILE - existence/version/contract gate for the device bridge.
validate_devpush_cli() {
  local path="$1" expected version help
  if [ ! -f "$path" ]; then
    echo "error: devpush is missing: $path" >&2
    echo "       rebuild it: (cd tools/devpush && cargo build --release --locked)" >&2
    return 1
  fi
  if [ ! -x "$path" ]; then
    echo "error: devpush is not executable: $path" >&2
    return 1
  fi
  expected="$(devpush_version)"
  version="$("$path" --version 2>&1 || true)"
  case "$version" in
    *"$expected"*) ;;
    *)
      echo "error: $path reports '$version', expected devpush $expected (stale CLI)." >&2
      echo "       rebuild it: (cd tools/devpush && cargo build --release --locked)" >&2
      return 1
      ;;
  esac
  help="$("$path" --help 2>&1 || true)"
  case "$help" in
    *capabilities*) ;;
    *)
      echo "error: $path --help does not expose the capabilities contract command (stale CLI)." >&2
      return 1
      ;;
  esac
  return 0
}

if [ "$SKIP_PUBLISH" != "1" ]; then
  DOTNET="${DOTNET:-dotnet}"
  if ! command -v "$DOTNET" >/dev/null 2>&1; then
    if [ -x "$HOME/.dotnet10/dotnet" ]; then
      DOTNET="$HOME/.dotnet10/dotnet"
    else
      echo "error: .NET 10 SDK not found (install it or set DOTNET=...)." >&2
      exit 2
    fi
  fi
fi

if [ "$SKIP_PUBLISH" = "1" ]; then
  if [ ! -x "$OUTPUT/3ds2apple-launcher" ]; then
    echo "error: --skip-publish needs an existing published launcher at $OUTPUT" >&2
    exit 2
  fi
  echo "[linux] reusing published launcher at $OUTPUT"
else
  echo "[linux] publishing self-contained linux-x64 launcher -> $OUTPUT"
  rm -rf "$OUTPUT"
  "$DOTNET" publish \
    "$REPO/launcher/windows/src/Launcher.Desktop/ThreeDsTwoApple.Launcher.Desktop.csproj" \
    -c Release -r linux-x64 --self-contained true \
    -p:EmbedDistributionPayload=false \
    -o "$OUTPUT"
fi

# Stale-publish guard: --skip-publish reuses an existing published folder, so a
# launcher built for an older version can silently end up in the release payload
# (the published v0.3.0 Linux tar carried a 0.2.2-beta6 launcher while the
# Windows/macOS assets reported 0.3.0). The .NET single-file bundle keeps
# deps.json as plain UTF-8, so the embedded project key is the launcher version.
EXPECTED_LAUNCHER_VERSION="$(expected_launcher_version || true)"
if [ -z "$EXPECTED_LAUNCHER_VERSION" ]; then
  echo "error: cannot read the expected launcher version from $REPO/launcher/windows/Directory.Build.props" >&2
  exit 2
fi
LAUNCHER_BUNDLE_VERSIONS="$(launcher_bundle_versions "$OUTPUT/3ds2apple-launcher")"
if [ -z "$LAUNCHER_BUNDLE_VERSIONS" ]; then
  echo "error: the staged launcher $OUTPUT/3ds2apple-launcher does not embed a 3ds2apple-launcher/<ver> deps.json key; cannot verify launcher version $EXPECTED_LAUNCHER_VERSION (stale publish folder?)" >&2
  exit 2
fi
if ! printf '%s\n' "$LAUNCHER_BUNDLE_VERSIONS" | grep -Fxq "\"3ds2apple-launcher/$EXPECTED_LAUNCHER_VERSION\""; then
  echo "error: stale launcher at $OUTPUT: expected launcher version $EXPECTED_LAUNCHER_VERSION, found $(printf '%s' "$LAUNCHER_BUNDLE_VERSIONS" | tr '\n' ' ')" >&2
  echo "       rebuild the launcher without --skip-publish, or point --output at a fresh publish folder." >&2
  exit 2
fi
echo "[linux] launcher version: $EXPECTED_LAUNCHER_VERSION (stale-publish guard)"

# The publish output can contain a portable debug-symbol file; it is not a
# runtime dependency of the self-contained launcher and must not ship.
find "$OUTPUT" -maxdepth 1 -name '*.pdb' -delete 2>/dev/null || true

for text in LICENSE NOTICE THIRD_PARTY.md; do
  if [ ! -f "$REPO/$text" ]; then
    echo "error: $text is missing from the repository root." >&2
    exit 2
  fi
  cp "$REPO/$text" "$OUTPUT/$text"
done

if [ "$MAKE_PAYLOAD" = "1" ]; then
  echo "[linux] staging P3 payload"
  # Tool CLIs are rebuilt from this checkout by default: the 0.4.1 Linux tar once
  # shipped a stale builder/target/release/3ds2apple-pack without the dlc
  # subcommand (Linux users could not import DLC). Only an explicit override is
  # allowed to skip the rebuild, and every staged CLI still passes the gate below.
  if [ "$SKIP_TOOL_BUILD" = "1" ]; then
    echo "[linux] WARN: --skip-tool-build set; using prebuilt tool CLIs without rebuilding" >&2
  else
    command -v "$CARGO" >/dev/null 2>&1 || {
      echo "error: cargo is required to rebuild the tool CLIs; pass --skip-tool-build only for explicit dev builds." >&2
      exit 2
    }
    if [ "$PACK_BIN_EXPLICIT" = "0" ]; then
      PACK_VERSION="$(builder_workspace_version)"
      if [ -z "$PACK_VERSION" ]; then
        echo "error: cannot read the builder workspace version from builder/Cargo.toml." >&2
        exit 2
      fi
      grep -q 'Dlc {' "$REPO/builder/pack/src/main.rs" || {
        echo "error: builder/pack/src/main.rs has no Dlc subcommand (launcher DLC import needs it)." >&2
        exit 2
      }
      echo "[linux] rebuilding 3ds2apple-pack $PACK_VERSION from source"
      ( cd "$REPO/builder" && "$CARGO" build --release -p builder-pack --locked ) || {
        echo "error: could not build 3ds2apple-pack (builder)." >&2
        exit 2
      }
      PACK_BIN="$REPO/builder/target/release/3ds2apple-pack"
    else
      echo "[linux] using explicit --pack-bin (validated, not rebuilt): $PACK_BIN"
    fi
    if [ "$DEVPUSH_BIN_EXPLICIT" = "0" ]; then
      echo "[linux] rebuilding devpush from source"
      ( cd "$REPO/tools/devpush" && "$CARGO" build --release --locked ) || {
        echo "error: could not build devpush (tools/devpush)." >&2
        exit 2
      }
      DEVPUSH_BIN="$REPO/tools/devpush/target/release/devpush"
    else
      echo "[linux] using explicit --devpush-bin (validated, not rebuilt): $DEVPUSH_BIN"
    fi
  fi
  validate_pack_cli "$PACK_BIN" || exit 2
  validate_devpush_cli "$DEVPUSH_BIN" || exit 2
  for required in "$SHELL_DIR/manifest.json" "$SHELL_DIR/3ds2apple-shell.ipa" "$PACK_BIN" "$DEVPUSH_BIN" "$PLUMESIGN"; do
    if [ ! -f "$required" ]; then
      echo "error: payload file missing: $required" >&2
      echo "       build it first (shell template: macOS build; pack: cargo build --release -p builder-pack;" >&2
      echo "       devpush: cargo build --release in tools/devpush; plumesign: official v2.7.3 Linux download)." >&2
      exit 2
    fi
  done
  mkdir -p "$OUTPUT/Shell" "$OUTPUT/Bin" "$OUTPUT/ThirdParty/Impactor" "$OUTPUT/licenses"
  cp "$SHELL_DIR/manifest.json" "$SHELL_DIR/3ds2apple-shell.ipa" "$OUTPUT/Shell/"
  cp "$PACK_BIN" "$OUTPUT/Bin/3ds2apple-pack"
  cp "$DEVPUSH_BIN" "$OUTPUT/Bin/devpush"
  cp "$PLUMESIGN" "$OUTPUT/ThirdParty/Impactor/plumesign-linux-x86_64"
  cp "$REPO/launcher/linux/vendor/PINS.json" \
     "$REPO/launcher/linux/vendor/LICENSE-Impactor-MIT.txt" \
     "$REPO/launcher/linux/vendor/LICENSE-apple-codesign-MPL-2.0.txt" \
     "$REPO/launcher/linux/vendor/README-source-and-licenses.txt" \
     "$OUTPUT/ThirdParty/Impactor/"
  cp "$REPO/LICENSE" "$REPO/NOTICE" "$REPO/THIRD_PARTY.md" "$OUTPUT/licenses/"
  chmod +x "$OUTPUT/3ds2apple-launcher" "$OUTPUT/Bin/3ds2apple-pack" "$OUTPUT/Bin/devpush" \
           "$OUTPUT/ThirdParty/Impactor/plumesign-linux-x86_64"
  # Stale guard: the staged bytes must be the validated source, and the staged
  # copy must still pass the capability/version gate (catches a wrong cp and a
  # reused --output folder).
  cmp -s "$PACK_BIN" "$OUTPUT/Bin/3ds2apple-pack" || {
    echo "error: staged Bin/3ds2apple-pack differs from the validated 3ds2apple-pack ($PACK_BIN)." >&2
    exit 2
  }
  cmp -s "$DEVPUSH_BIN" "$OUTPUT/Bin/devpush" || {
    echo "error: staged Bin/devpush differs from the validated devpush ($DEVPUSH_BIN)." >&2
    exit 2
  }
  validate_pack_cli "$OUTPUT/Bin/3ds2apple-pack" || exit 2
  validate_devpush_cli "$OUTPUT/Bin/devpush" || exit 2
  echo "[linux] tool CLIs: 3ds2apple-pack $(builder_workspace_version) ($(sha256sum "$OUTPUT/Bin/3ds2apple-pack" | cut -d' ' -f1 | cut -c1-16)…), devpush $(devpush_version) ($(sha256sum "$OUTPUT/Bin/devpush" | cut -d' ' -f1 | cut -c1-16)…)"
  echo "[linux] payload: Shell + plumesign-linux + pack + devpush + licences"
fi

if [ "$MAKE_LOCAL_AOT" = "1" ]; then
  echo "[linux] staging Linux local-AOT toolchain"
  if [ -z "$LLVM_DIR" ] || [ ! -x "$LLVM_DIR/clang" ]; then
    echo "error: --local-aot needs --llvm-dir (or WINBUILD_LLVM_DIR) containing clang/llvm-ar/ld64.lld" >&2
    exit 2
  fi
  if [ ! -x "$RECOMPILER_BIN" ]; then
    echo "error: --local-aot needs --recompiler-bin (3dsrecomp Linux build): $RECOMPILER_BIN" >&2
    exit 2
  fi
  for tool in clang llvm-ar ld64.lld; do
    [ -x "$LLVM_DIR/$tool" ] || { echo "error: missing LLVM tool: $LLVM_DIR/$tool" >&2; exit 2; }
  done
  # Deterministic staging: rebuild Bin/llvm from scratch so a reused output
  # directory (--skip-publish) cannot accumulate stale nested copies. 0.3.1
  # shipped a duplicated lib/clang/23/include/include tree (~16.5 MB) this way.
  rm -rf "$OUTPUT/Bin/llvm"
  mkdir -p "$OUTPUT/Bin/llvm/bin" "$OUTPUT/Bin/llvm/lib" "$OUTPUT/tools/winbuild" "$OUTPUT/licenses"
  # Only the tools the launcher's local build invokes; llvm-nm/llvm-objdump were
  # only used by the Bash dev-time validation fallback and are not embedded
  # (Mach-O validation in the packaged launcher is done in C#).
  cp -L "$LLVM_DIR/clang" "$LLVM_DIR/llvm-ar" "$LLVM_DIR/ld64.lld" "$OUTPUT/Bin/llvm/bin/"
  RESOURCE_DIR="$("$LLVM_DIR/clang" -print-resource-dir 2>/dev/null || true)"
  if [ -n "$RESOURCE_DIR" ] && [ -d "$RESOURCE_DIR/include" ]; then
    RESOURCE_VERSION="$(basename "$RESOURCE_DIR")"
    mkdir -p "$OUTPUT/Bin/llvm/lib/clang/$RESOURCE_VERSION"
    cp -a "$RESOURCE_DIR/include" "$OUTPUT/Bin/llvm/lib/clang/$RESOURCE_VERSION/include"
  else
    echo "error: could not locate clang resource headers (lib/clang/<ver>/include)" >&2
    exit 2
  fi
  # Bundle the shared libraries the distro LLVM binaries link against. The
  # launcher prepends Bin/llvm/lib to LD_LIBRARY_PATH; system libc is not copied.
  for binary in "$OUTPUT/Bin/llvm/bin/"*; do
    ldd "$binary" 2>/dev/null | awk '/=> \/|^\// {print $3}' | while read -r lib; do
      [ -f "$lib" ] || continue
      base="$(basename "$lib")"
      case "$base" in
        libc.so*|libm.so*|libpthread.so*|libdl.so*|librt.so*|ld-linux*|libgcc_s.so*|libstdc++.so*) ;;
        *) cp -L "$lib" "$OUTPUT/Bin/llvm/lib/$base" 2>/dev/null || true ;;
      esac
    done
  done
  cp -a "$REPO/tools/winbuild/darwin-stubs" "$OUTPUT/tools/winbuild/"
  cp "$REPO/ios/zakuro-ios/gamepack/zk_gamepack_shim.c" "$OUTPUT/tools/winbuild/zk_gamepack_shim.c"
  cp -a "$REPO/ios/zakuro-ios/include" "$OUTPUT/tools/winbuild/include"
  cp "$RECOMPILER_BIN" "$OUTPUT/Bin/3dsrecomp"
  chmod +x "$OUTPUT/Bin/3dsrecomp" "$OUTPUT/Bin/llvm/bin/"* "$OUTPUT/Bin/llvm/lib/"*.so* 2>/dev/null || true
  # Strip debug symbols from the project-built and Linux LLVM tools. The
  # official Linux LLVM tarball is not stripped (clang/ld64.lld are ~280/210 MB
  # with symtab/strtab); the launcher only executes the code. The LLVM licence
  # (Apache-2.0 WITH LLVM-exception) allows redistributing modified binaries;
  # official Impactor/plumesign binaries are never modified. If no strip tool is
  # available the payload is still correct, just larger.
  if command -v strip >/dev/null 2>&1; then
    if [ "${THREEDS2APPLE_KEEP_LLVM_UNMODIFIED:-0}" = "1" ]; then
      # Policy opt-out: keep the official LLVM binaries byte-identical to the
      # pinned upstream tarball; only the project-built 3dsrecomp is stripped.
      strip --strip-all "$OUTPUT/Bin/3dsrecomp" 2>/dev/null || true
      echo "[linux] stripped 3dsrecomp; official LLVM tools left unmodified"
    else
      strip --strip-all "$OUTPUT/Bin/3dsrecomp" "$OUTPUT/Bin/llvm/bin/"* 2>/dev/null || true
      echo "[linux] stripped debug symbols from the local-AOT tools"
    fi
  else
    echo "[linux] WARN: strip not found; local-AOT tools keep debug symbols" >&2
  fi
  # Toolchain licence texts are additional evidence: stage them under distinct
  # names so the upstream files (both named LICENSE) can never overwrite the
  # repository licence texts staged in the payload step above. 0.3.0 shipped a
  # Linux tar whose licenses/LICENSE was the LLVM licence because of exactly
  # that basename collision; the guard below now makes it a build failure.
  if [ -f /usr/share/licenses/llvm/LICENSE ]; then
    cp /usr/share/licenses/llvm/LICENSE "$OUTPUT/licenses/LLVM-LICENSE.txt"
  fi
  for license in "$REPO/third_party/3dsrecomp/LICENSE" "$REPO/third_party/3dsrecomp/LICENSE.txt"; do
    if [ -f "$license" ]; then
      cp "$license" "$OUTPUT/licenses/3dsrecomp-LICENSE.txt"
      break
    fi
  done
  LLVM_VERSION="$( ( "$OUTPUT/Bin/llvm/bin/clang" --version 2>/dev/null || true ) | head -1)"
  {
    echo "{"
    echo '  "schema": "3ds2apple-linux-local-aot/1",'
    echo '  "llvm": "'"$LLVM_VERSION"'",'
    echo '  "ld64": "'"$( ("$OUTPUT/Bin/llvm/bin/ld64.lld" --version 2>/dev/null || true) | head -1 )"'",'
    echo '  "recompiler": "'"$(sha256sum "$OUTPUT/Bin/3dsrecomp" | awk '{print $1}')"'",'
    echo '  "note": "Official open-source LLVM + 3dsrecomp binaries; the exact LLVM pin is 23.1.7 and this file records the version actually staged."'
    echo "}"
  } > "$OUTPUT/PINS-local-aot.json"
  echo "[linux] local AOT: 3dsrecomp + $LLVM_VERSION + Darwin stubs/shim/include"
fi

# Cheap guard: the three repository licence texts in licenses/ must still be the
# repository files after every staging step (payload + optional local-AOT
# toolchain licences), so a future basename collision fails the build instead of
# shipping a wrong license text. Only checked when the payload staged them.
if [ "$MAKE_PAYLOAD" = "1" ]; then
  for text in LICENSE NOTICE THIRD_PARTY.md; do
    if ! cmp -s "$REPO/$text" "$OUTPUT/licenses/$text"; then
      echo "error: licenses/$text no longer matches the repository $text (a toolchain licence overwrote it)" >&2
      exit 2
    fi
  done
fi

BIN="$OUTPUT/3ds2apple-launcher"
chmod +x "$BIN"
echo "[linux] launcher: $BIN"
echo "[linux] self-test: $BIN --self-test"

if [ "$MAKE_TAR" = "1" ]; then
  TAR="${THREEDS2APPLE_TAR:-$(dirname "$OUTPUT")/$(basename "$OUTPUT").tar.gz}"
  mkdir -p "$(dirname "$TAR")"
  # gzip -9 (tar's built-in gzip level is the default 6) squeezes another
  # ~1-2% out of the ~250 MB archive at negligible build-time cost.
  tar -cf - -C "$(dirname "$OUTPUT")" "$(basename "$OUTPUT")" | gzip -9 > "$TAR"
  echo "[linux] archive: $TAR"
fi
