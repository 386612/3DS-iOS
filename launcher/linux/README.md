# 3ds2apple Linux launcher

Linux desktop launcher for 3ds2apple. It reuses the shared Avalonia UI and engine
sources from launcher/windows (same Library, Deploy and Settings pages, same
launcher state and build-package formats); the macOS SwiftUI launcher is only a
functional/parity reference and is not compiled here.

## What works

- Self-contained `linux-x64` GUI: Library (import ROM/.32a, export dialog, build
  cache), Deploy, Settings; `--self-test` and the headless `--ui-smoke` mode run
  on Linux (X11/Wayland; Xvfb/WSLg works for screenshots).
- Signing/installing uses the official `plumesign-linux-x86_64` from Impactor
  v2.7.3 (SHA-256 pinned in `vendor/PINS.json`, never committed):
  - Settings → "Sign in with plumesign" opens a terminal for
    `plumesign account login`; the Apple ID/password/2FA stay in that terminal
    and in plumesign's own store (`~/.config/PlumeImpactor`). The launcher only
    reads whether an account is saved; it never sees or logs credentials.
  - Deploy composes the ROM-free app IPA and runs
    `plumesign sign --package <ipa> --apple-id --register-and-install --udid <udid> -o <signed.ipa>`
    (falling back to sign + `device --install`), then pushes game data through the
    Linux `devpush` device bridge. The composed GameCatalog never carries a
    bundled-ROM `romFile` (nor `romSha256`/`romBytes`), even for packs imported
    from a `.32a` that embeds its GameRom: the data lives in Documents/Games, and
    a catalogue `romFile` would make iOS require `Roms/<TITLEID>.<ext>` inside
    the app bundle and block launch.
  - "Refresh signing" re-signs/overwrite-installs the last composed or exported IPA
    without recompiling or recomposing it (free Apple ID 7-day renewal; app data in
    Documents/saves is kept).
- Devices are discovered through `devpush` (Linux build) with a read-only
  `usbmuxd` fallback (`/var/run/usbmuxd`; override with
  `THREEDS2APPLE_USBMUXD_SOCKET`). USB + unlock + Trust is required.
- Imported `.32a` packages deploy without recompiling: their embedded GamePack +
  build cache are used directly.
- Export uses the same core as the Windows launcher: the `.32a` ROM entry is
  written with level-1 deflate (shared pack CLI) and a single-game IPA embeds the
  ROM at `CompressionLevel.Fastest`, so exports are roughly **55–65 %** (`.32a`)
  and **39–55 %** (IPA) faster at **+1.2–4.6 %** / **+9.5–10.1 %** size. Retry
  builds skip the repeated ROM SHA-256 when the recorded size and last-write time
  still match, and the launcher log carries per-step timings (`Local build
  timing:`, `compose timing:`, `single-game IPA timing:`, `deploy timing:`).
- **Local AOT build on Linux (P2)**: when the payload includes the local-AOT tools
  (`Bin/3dsrecomp`, `Bin/llvm/bin/{clang,llvm-ar,ld64.lld}`, `Bin/llvm/lib/clang/<ver>/include`,
  `tools/winbuild/darwin-stubs`, the GamePack shim and headers), Deploy/Library can
  compile a user's ROM into a real arm64 iOS GamePack on this PC (3dsrecomp →
  clang `-target arm64-apple-ios16.0` → ld64.lld), then record/export a `.32a`.
  No Apple SDK, macOS or Windows is used. The staged LLVM pin is the exact official 23.1.6 release; the actual version is
  written to the payload's `PINS-local-aot.json` (no version is misreported).
- **Update-aware matrix AOT (0.5.3)**: a game whose runtime loads `update.cia` must be
  compiled from that update, not the base ROM. The headless matrix path
  `linux-device-test --rom <base> --update <update.cia>` imports the update through
  `UpdatePackageService` (extracts content 0, records its title ID/version/bytes/
  SHA-256), builds the GamePack from content 0, and writes the update identity into
  the package `GameInfo.json`. If the conventional `../update/<name>_update.cia`
  exists and `--update` is omitted, the harness refuses the base-only build
  (`AOT_UPDATE_REQUIRED`) so a matrix pack cannot silently mismatch the runtime;
  games without a decrypted update stay base-only.
- **Repeat local-AOT builds reuse objects (0.3.4)**: the generated clang wrapper
  keeps a content-addressed object cache in the portable workspace's
  `workspace/cc-cache` (keyed by the clang binary, Darwin stubs/resource trees,
  codegen and compiler flags, the generated headers and the source C; output and
  input paths are excluded). A cache hit copies the cached arm64 object; a miss
  compiles normally and stores it atomically; any cache problem falls back to a
  real compile. Measured on a quiet host with the release payload: a warm rebuild of
  the same ROM takes **6–10 s** instead of **190–300 s**, while a cold build costs
  **under 2%** more; the GamePack dylib is byte-identical. The folder is safe to
  delete at any time (it refills on the next build). `THREEDS2APPLE_CC_CACHE=0`
  disables reuse, `THREEDS2APPLE_CC_SERIAL=1` serialises compilers for the
  single-thread fallback, and `THREEDS2APPLE_CC_CACHE_DIR` overrides the cache
  location. The launcher log reports `Local build cc-cache: hits=… misses=…`
  after 3dsrecomp.
- **Cache size limit / GC (0.3.5)**: the cache is bounded by
  `THREEDS2APPLE_CC_CACHE_MAX_MB` (default **2048 MB**; **0 disables the cap** and
  keeps the old unbounded behaviour for power users). After a successful build the
  launcher prunes finished cache objects in least-recently-used order (hits refresh
  the timestamp) until the directory fits, and logs
  `Local build cc-cache: pruned N object(s), X MB reclaimed (limit …, now …)`.
  In-progress temp files (hidden names) and every non-cache file are never touched;
  a missing/unreadable cache directory, a failed delete or an invalid value falls
  back to the default limit or is only logged — cache maintenance never fails the
  build.

## Optional texture packs (0.3.6)

Library cards accept a Citra/Azahar PNG texture pack as a folder or .zip. The
launcher validates `pack.json` / the `tex1_<w>x<h>_<hash>_<format>.png` naming,
stores the pack per game in the portable data root (Windows/Linux
`textures/<TITLEID>`, macOS `out/launcher-textures/<TITLEID>`) and
pushes it with the game data to
`Documents/data/<TITLEID>/mods/<TITLEID>/textures`; `GameInfo.json` gains an
optional `texturePack` metadata block. Only colour PNGs are supported (DDS/KTX
and normal maps are ignored); packs are user-supplied local data and are never
bundled into the signed IPA or committed to git. The Library card exposes
import / remove / re-push textures; the deploy flow replaces the remote texture
directory so a removed pack does not linger on the phone.

Library cards also accept a **decrypted** game-update CIA for an existing base
game. The launcher inspects it (update title, base title, version, contents; an
encrypted update is rejected with `encrypted update; decrypt it first`), stores
the CIA per base title (Windows/Linux workspace `updates/<BASE_TITLEID>`), extracts content 0 for the local AOT build
and builds that GamePack with the **base title ID** for the shim/install name.
The original update CIA is pushed to `Documents/Games/<BASE_TITLEID>/update.cia`;
`GameInfo.json` gains an optional `update` metadata block
(`file`/`titleID`/`version`/`bytes`/`sha256`) without changing schema 1. The
base game's ROM/GameInfo/cover stay unchanged, and the update is never imported
or pushed as a separate game. The update archive is user-supplied local data and
is never bundled into the IPA or committed to git.

For **streaming-sized ROMs at or above 1 GiB** the pushed manifest records
`rom.size` but deliberately omits the optional `rom.sha256`: the shell would
otherwise SHA-256 the whole multi-GB file at startup (observed as iOS jetsam
before streaming began). Schema 1 already treats `rom.size` and `rom.sha256`
as optional, so old shells remain compatible; ordinary small ROMs still include
the hash, and the launcher's own build identity/deploy marker keeps the full
source-ROM hash independently.

## Build

Requirements: .NET 10 SDK (or set `DOTNET`) for building on a Linux x86-64 host.
The release payload additionally needs:

- the macOS-built shell template (from the local macOS VM);
- the Rust `3ds2apple-pack` and `devpush` Linux builds;
- the official plumesign-linux binary (downloaded and pinned, never committed);
- for `--local-aot`: the exact official LLVM 23.1.6 Linux toolchain (`clang`,
  `llvm-ar`, `ld64.lld`, `lib/clang/23/include`) and a Linux `3dsrecomp` release
  build (clone `third_party/3dsrecomp` at the pinned revision and
  `cargo build --release`).

    # developer build (no payload)
    ./launcher/linux/build-linux.sh

    # release payload + tar.gz (P1/P3 + P2 local AOT)
    ./launcher/linux/build-linux.sh --payload --local-aot --tar \
      --shell-dir /path/to/out/shell \
      --pack-bin  builder/target/release/3ds2apple-pack \
      --devpush-bin tools/devpush/target/release/devpush \
      --plumesign launcher/linux/vendor/plumesign-linux-x86_64 \
      --llvm-dir third_party/llvm-23.1.6-linux/bin \
      --recompiler-bin third_party/3dsrecomp/target/release/3dsrecomp

With `--payload` the script **rebuilds** `3ds2apple-pack`
(`cargo build --release -p builder-pack --locked`) and `devpush`
(`cargo build --release --locked`) from the current checkout, then version- and
capability-gates the staged `Bin/` CLIs before packaging: `3ds2apple-pack --help`
must expose `dlc`, `update`, `builds` and `auto-launch` (0.4.1 shipped a stale
binary without `dlc`, so Linux users could not import DLC). `--pack-bin`, 
`--devpush-bin` or `--skip-tool-build` are the explicit overrides for dev builds;
a stale or mismatched binary fails the build instead of being copied.

Output: `out/launchers/3ds2apple-launcher-linux-x64/` (+ `.tar.gz`). The payload
layout matches `DistributionLayout.LinuxExpectedRelativePaths`:

    Shell/manifest.json, Shell/3ds2apple-shell.ipa
    ThirdParty/Impactor/plumesign-linux-x86_64 (+ PINS/licences/README)
    Bin/3ds2apple-pack, Bin/devpush
    Bin/3dsrecomp, Bin/llvm/bin/{clang,llvm-ar,ld64.lld}, Bin/llvm/lib/clang/<ver>/include
    tools/winbuild/darwin-stubs, tools/winbuild/zk_gamepack_shim.c, tools/winbuild/include
    PINS-local-aot.json
    licenses/LICENSE, licenses/NOTICE, licenses/THIRD_PARTY.md (the three repository
      licence texts, copied verbatim; the optional local-AOT toolchain licences are
      staged as licenses/LLVM-LICENSE.txt and licenses/3dsrecomp-LICENSE.txt and
      never replace the repository texts)

Run the packaged build with `/path/to/3ds2apple-launcher --self-test`, then start
the GUI. On a headless machine use `xvfb-run -a ./3ds2apple-launcher`.

### `--skip-publish` and the stale-publish guard

`--skip-publish` reuses the launcher already published in `--output` instead of
running `dotnet publish` (used to stage the payload on a host without .NET), but
it never rebuilds that launcher: pointing it at an old publish folder silently
packages the old version. The published v0.3.0 Linux tar was built that way and
reported `0.2.2-beta6` while the Windows/macOS assets reported `0.3.0`.

`build-linux.sh` therefore runs a stale-publish guard right after the
publish/reuse step: it reads `<Version>` from
`launcher/windows/Directory.Build.props` and compares it with the
`3ds2apple-launcher/<ver>` deps.json project key embedded in the staged .NET
single-file launcher bundle (plain UTF-8; nothing is extracted or executed). A
mismatch, or a bundle without the key, exits 2 — rebuild without
`--skip-publish` or point `--output` at a fresh publish folder.
`scripts/release/verify-release.sh` performs the same cross-check on the release
Linux tar, so a stale launcher also fails the release gate.

## Signing dependency and licences

`launcher/linux/vendor/plumesign-linux-x86_64` is the unmodified official Impactor
v2.7.3 Linux binary (SHA-256/size in `vendor/PINS.json`; download it from the
upstream release). It is never committed (`vendor/.gitignore`) and is only
executed, not modified. Impactor is MIT; the embedded apple-codesign library is
MPL-2.0 — see `vendor/LICENSE-*.txt` and `vendor/README-source-and-licenses.txt`.
The local-AOT payload additionally carries the official LLVM licence
(Apache-2.0 WITH LLVM-exception) as `licenses/LLVM-LICENSE.txt` and the 3dsrecomp
licence as `licenses/3dsrecomp-LICENSE.txt` when those sources are available;
`licenses/{LICENSE,NOTICE,THIRD_PARTY.md}` always stay the repository texts.
The launcher provides no ROM, key, IPA or game asset and never uploads anything.

## Real-device acceptance

1. Connect the iPhone/iPad by USB, unlock and tap Trust; install/start usbmuxd.
2. Settings → Sign in with plumesign; enter the Apple ID and 2FA in the terminal.
3. Import a ROM or an already-built `.32a`; with the local-AOT payload, Deploy
   compiles the ROM into a real GamePack on Linux (no Windows/macOS build needed).
4. Deploy: build (only when the cache is stale) → compose → plumesign sign/install →
   devpush push → verify.
5. After 7 days (free Apple ID), press Refresh signing; the app is overwrite-installed
   and existing Documents/saves stay intact.

## Payload state (0.3.0)

The published 0.3.0 payload carries the exact official LLVM **23.1.6** toolchain
and the Linux `Bin/3dsrecomp`. `PINS-local-aot.json` records the actual staged
versions and the recompiler SHA-256, and `scripts/release/verify-release.sh`
pins LLVM 23.1.6 and cross-checks that digest against the shipped
`Bin/3dsrecomp`.

Remaining follow-ups are not release blockers: AppImage/desktop-entry packaging
(the release artifact is the launcher-folder `tar.gz`), and the local-AOT path
has had less real-device exposure than the Windows path — report issues on the
tracker.
