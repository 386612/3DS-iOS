#!/usr/bin/env bash
# zakuro-patches.sh — apply the repository's local Zakuro patches to a checkout.
#
# Sourced by:
#   scripts/build-zakuro-ios.sh
#   scripts/build-linked-ios-lib.sh
#
# The patches in ios/zakuro-ios/patches/ are changes to the upstream Zakuro
# checkout (which is gitignored and never committed), text except for the
# precompiled SPIR-V of the fifth round's fragment shader builds:
#
#   0001-vulkan-presenter.patch           MoltenVK lookup, pipeline cache, presenter layouts/viewports/rotation (groups old 0001-0002, 0008-0010)
#   0002-gpu-diagnostics-vertex.patch     GPU timing/pass/sort/draw classes/fragment builds, vertex fetch/probe/attribute/stall, texture copy/readback (old 0003-0007, 0013-0020)
#   0003-rom-streaming.patch              ROM prefix streaming and window cache (old 0021-0022)
#   0004-texture-pack.patch               texture pack memory/hash/HD streaming/coverage/flip (old 0023-0026, 0029)
#   0005-linear-memory-dlc.patch          linear memory region + DLC probe/diagnostics (old 0027-0028)
#   0006-settings-compliance.patch        enhancements LIST removal, camera/cfg/console settings, system profile (old 0011, 0030, 0032)
#   0007-amiibo-nfc.patch                 amiibo/NFC live tag, decrypted dump, identity-only, decrypted-only (old 0031, 0033, 0037, 0038)
#   0008-shared-font-home.patch          shared font path/CJK/user block, home symbol glyph (old 0034-0036, 0039)
#   0009-runtime-kbr.patch                render-scale reload + AddressArbiter waiter cleanup (old 0040-0041)
#
# Application is idempotent: a patch already in the tree is reported and
# skipped, so re-running a build script is safe even when the checkout was
# patched by hand (the documented manual step).
#
# Compatibility: system bash 3.2 on macOS. No bash-4 features.
#
# Failure policy: a patch that neither applies nor is already applied is a
# warning, not a build failure (upstream `main` can drift; the build still
# produces a working library, only without that local change). Set
# ZAKURO_STRICT_PATCHES=1 to make it fatal for reproducible release builds.

declare -a ZAKURO_PATCHES_APPLIED=()
declare -a ZAKURO_PATCHES_SKIPPED=()
declare -a ZAKURO_PATCHES_FAILED=()

# Applies every ios/zakuro-ios/patches/*.patch under <zakuro_dir>.
# Prints one line per patch and a summary; sets ZAKURO_PATCHES_* arrays and
# ZAKURO_PATCH_FAILURES. Returns 1 only with ZAKURO_STRICT_PATCHES=1 and a
# failed patch; 0 otherwise (including "no patches/no checkout").
apply_zakuro_patches() {
  local zakuro_dir="$1"
  local root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  local patch_dir="${root}/ios/zakuro-ios/patches"

  ZAKURO_PATCHES_APPLIED=()
  ZAKURO_PATCHES_SKIPPED=()
  ZAKURO_PATCHES_FAILED=()
  ZAKURO_PATCH_FAILURES=0

  if [[ ! -d "$zakuro_dir/.git" ]]; then
    printf '[patches] no Zakuro checkout at %s, patches not applied\n' "$zakuro_dir"
    return 0
  fi
  if [[ ! -d "$patch_dir" ]]; then
    printf '[patches] no patch directory at %s\n' "$patch_dir"
    return 0
  fi

  local patch name
  for patch in "$patch_dir"/*.patch; do
    [[ -e "$patch" ]] || continue
    name="$(basename "$patch")"
    if git -C "$zakuro_dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
      ZAKURO_PATCHES_SKIPPED+=("$name")
      printf '[patches] already applied: %s\n' "$name"
    elif git -C "$zakuro_dir" apply --check "$patch" >/dev/null 2>&1; then
      if git -C "$zakuro_dir" apply "$patch"; then
        ZAKURO_PATCHES_APPLIED+=("$name")
        printf '[patches] applied: %s\n' "$name"
      else
        ZAKURO_PATCHES_FAILED+=("$name")
        printf '[patches] warning: %s did not apply (git apply failed)\n' "$name" >&2
      fi
    else
      ZAKURO_PATCHES_FAILED+=("$name")
      if [[ "${ZAKURO_STRICT_PATCHES:-0}" == "1" ]]; then
        printf '[patches] Zakuro HEAD: ' >&2
        git -C "$zakuro_dir" rev-parse HEAD >&2 || true
        printf '[patches] lib.rs first lines:\n' >&2
        sed -n '1,12p' "$zakuro_dir/crates/zakuro-core/src/lib.rs" | cat -vet >&2
        printf '[patches] fs.rs add_file lines:\n' >&2
        grep -n -B2 -A5 'add_file' "$zakuro_dir/crates/zakuro-core/src/services/fs.rs" | head -12 | cat -vet >&2
        printf '[patches] fs.rs make_session lines:\n' >&2
        grep -n -B2 -A15 'fn make_session' "$zakuro_dir/crates/zakuro-core/src/services/fs.rs" | head -20 | cat -vet >&2
        printf '[patches] System::step locations:\n' >&2
        grep -n -A8 'pub fn step(&mut self, deadline' "$zakuro_dir/crates/zakuro-core/src/lib.rs" | cat -vet >&2
        printf '[patches] apply diagnostics for %s:\n' "$name" >&2
        git -C "$zakuro_dir" apply --check --verbose "$patch" || true
      fi
      printf '[patches] warning: %s does not apply to this checkout; upstream main may have moved\n' \
        "$name" >&2
      printf '[patches]   the build continues without that local change; re-pin or update the patch\n' >&2
    fi
  done

  ZAKURO_PATCH_FAILURES=${#ZAKURO_PATCHES_FAILED[@]}
  printf '[patches] %d applied, %d already applied, %d failed\n' \
    "${#ZAKURO_PATCHES_APPLIED[@]}" "${#ZAKURO_PATCHES_SKIPPED[@]}" "$ZAKURO_PATCH_FAILURES"

  if [[ "$ZAKURO_PATCH_FAILURES" -gt 0 && "${ZAKURO_STRICT_PATCHES:-0}" == "1" ]]; then
    printf '[patches] error: %d patch(es) failed and ZAKURO_STRICT_PATCHES=1\n' \
      "$ZAKURO_PATCH_FAILURES" >&2
    return 1
  fi
  return 0
}
