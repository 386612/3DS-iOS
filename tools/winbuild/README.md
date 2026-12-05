# winbuild — local GamePack cross-build with open-source LLVM + LLD (no macOS SDK)

Part of 3ds2apple (Apache-2.0). Status: **in production** — proven on a Linux/WSL
host (2026-11-14) and now the only GamePack build path of the Windows launcher,
which runs the same official LLVM release and the same command lines (see below)
and has been exercised end-to-end on Windows 11 for 0.1.0 (import, local compile,
install, push, play).

This directory is the no-Apple-SDK answer to: *can a Windows launcher compile a
3dsrecomp-generated C game into an arm64 iOS GamePack dylib without a Mac?*

**Yes, technically and legally** — but it is not a drop-in replacement for the
macOS/Xcode path yet. It replaces the iPhoneOS SDK with hand-written ISO C stub
headers and `-undefined dynamic_lookup`, and Apple's `ld64` with LLVM's
`ld64.lld`. No Apple file is used, copied or redistributed.

## Result at a glance (0.1.x prototype pin, measured on the prototype host, 2026-11-14)

Host: WSL2 Ubuntu 26.04 x86_64, 16 logical CPUs, LLVM 21.1.8 from Ubuntu debs
(clang + ld64.lld + llvm-ar; llvm-nm/llvm-objdump are optional dev-time
validation fallbacks, not part of the packaged launchers), no Apple SDK, no Xcode.
Input: the real 3dsrecomp output of a retail title (`build/game/retail-title`, 637 MB,
489 `.c` + 136 `.h`, gitignored).

| Artifact | Command | Result |
|---|---|---|
| device GamePack | `tools/winbuild/build-gamepack.sh retail-title --code-dir build/game/retail-title --title-id 0004000000055E00 --target device --out build/winbuild --jobs 16` | **230,000,000-ish bytes Mach-O arm64 dylib**, `platform ios`, `minos 16.0`, install name `@rpath/GamePack-0004000000055E00.dylib`, 11 exports (GamePack ABI + recomp tables), **1** undefined import (`_zk_register_gamepack`), sha256 `8c03c33882189f810cbce2089ee20176a21900dab431402020e085d3327fbce2` |
| simulator GamePack | same with `--target sim` | **270,093,816 B** x86_64 Mach-O, `platform iossimulator`; **ran in the real iOS Simulator shell+harness with AOT active and 0.00% interpreted** (10 min 16 s wall / 148 min 49 s CPU with `--jobs 16`); sha256 `61a1d89b…` for the task-26 fresh-C build (`41a470ea…` differs only in the 8-byte `LC_UUID`) |
| toolchain selfcheck | `tools/winbuild/build-gamepack.sh --selfcheck` | 30 checks, 0 failures (both targets: compile, link, ABI exports, undefined host symbol, Mach-O validation) |

Full build wall time: **9 min 10 s** with `--jobs 16` (135 min 51 s user CPU; the
compile is CPU-bound, about 6 s of CPU per 1.1-1.3 MB generated file).

### LLVM 23.1.7 pin re-verification (0.5.5, 2026-12-05)

The 0.5.5 winbuild pin moved from LLVM 23.1.6 to **23.1.7** (`llvmorg-23.1.7`,
released 2026-12-02), the current upstream release. The official
`LLVM-23.1.7-Linux-X64.tar.zst` was downloaded from the GitHub release, its
SHA-256 was checked against `llvm-manifest.json`
(1,201,033,408 B / `bfee2ae6c504a25959214f4af7bfaa7e29b4aaef54f98f59daa3385449c5baf0`),
and the toolchain selfcheck was rerun on the same WSL2 Ubuntu 26.04 host:

* `clang --version` -> **clang version 23.1.7**; `ld64.lld --version` -> **LLD 23.1.7**.
* `clang -print-resource-dir` -> `…/lib/clang/23` (the script discovers it; no path is hard-coded).
* `tools/winbuild/build-gamepack.sh --selfcheck` -> **30 checks, 0 failures** (arm64 device
  + x86_64 simulator: compile, archive, link with `ld64.lld`, Mach-O validation,
  ABI exports, undefined `zk_register_gamepack`).
* A minimal C file also compiled and linked directly to an arm64 `platform ios`
  Mach-O dylib with `clang -target arm64-apple-ios16.0 -nostdinc` + `ld64.lld`.
* Windows install moved from the NSIS `.exe` to the MSI
  (`LLVM-23.1.7-win64.msi`, 639,592,177 B,
  SHA-256 `cd0b22824b56c238f1049d87d62e849469b1cc8e8101b594e1d96d66d12ddbac`, plus a
  Sigstore `.jsonl` attestation); the staged payload layout
  (`Bin/llvm/bin`, `Bin/llvm/lib/clang/23/include`) is unchanged.
* The Windows payload itself was not re-run here (no Windows host in this change):
  the MSI digests come from the GitHub API metadata and the Windows real-machine
  `--self-test` remains the acceptance step.

### Compared with the Xcode-built 0.2.0-beta1 pack (same game)

The shipped `GamePack-0004000000055E00.dylib` from the macOS/Xcode pipeline
(218,224,144 bytes, extracted for comparison from the local test IPA) and this
LLVM/LLD build are structurally identical:

| Property | Xcode pipeline | winbuild (LLVM 21.1.8 + ld64.lld) |
|---|---|---|
| Mach-O | arm64 dylib, `NOUNDEFS DYLDLINK TWOLEVEL NO_REEXPORTED_DYLIBS` | identical flags |
| platform/minos | `ios` / `16.0` | `ios` / `16.0` (`sdk` 16.0 vs 26.5 — informational only) |
| install name | `@rpath/GamePack-0004000000055E00.dylib` | identical |
| exports | 11: `zk_gamepack_{title_id,abi_version,register}`, `recomp_{abi,generation,entry_count,entries,module_count,modules,origins,natives}` | identical set |
| undefined imports | `_zk_register_gamepack`, `dyld_stub_binder` | `_zk_register_gamepack` only (lld uses chained fixups, no stub binder) |
| size | 218,224,144 B | 229,999,112 B (+5.4%, upstream vs Apple codegen) |
| UUID | present | present |

Both dylibs resolve everything but `zk_register_gamepack` from the host app /
libSystem at `dlopen()` time. The runtime risk of the LLVM path is therefore
code generation quality, not the Mach-O format or ABI.

## Why this is legal and shippable (with the right packaging)

* **LLVM/Clang/lld** are open source under **Apache-2.0 WITH LLVM-exception**.
  The pinned upstream release SHA-256 in `llvm-manifest.json` stays
  authoritative. The Windows launcher ships clang/llvm-ar/ld64.lld from the
  official Windows release unmodified (that release is already stripped); the
  Linux launcher may strip debug symbols from the official Linux binaries to
  cut the payload, which the LLVM licence permits, and always ships the licence
  text + copyright notices. The `THREEDS2APPLE_KEEP_LLVM_UNMODIFIED=1` build
  switch keeps the official Linux LLVM files byte-identical. Official Impactor
  (MIT/MPL-2.0) binaries are never modified.
* **No Apple SDK** is used: `-nostdinc` + `tools/winbuild/darwin-stubs/include`
  (hand-written ISO C declarations) replace every SDK header; there is no
  `.tbd`, no stub library, no Xcode component on the build machine.
* **libSystem stays on the phone.** `-undefined dynamic_lookup` leaves libc /
  math / `__stack_chk_*` calls and `zk_register_gamepack` undefined; dyld
  resolves them from libSystem and the signed app when the shell loads the
  pack. This is not a new mechanism: the Xcode-built pack already relies on
  the same flag and the same undefined `zk_register_gamepack`.
* The generated C is *user-derived* game code; it is never committed and never
  distributed by the project (already the rule for `build/game/`).

Not redistributable, still required on the user side: Xcode/iOS SDK only if the
user chooses the macOS path, and the user's own ROM.

## Packaging subset and size policy (0.3.x)

The launchers embed only what their local GamePack build actually invokes:

* Windows `Bin/llvm/bin/`: `clang.exe`, `llvm-ar.exe`, `ld64.lld.exe`, plus
  `lib/clang/23/include` and `LICENSE.TXT` (copied unmodified from the official
  Windows MSI, which is already stripped).
* Linux `Bin/llvm/bin/`: `clang`, `llvm-ar`, `ld64.lld`, plus resource headers,
  required shared libraries and `LICENSE.TXT`. `build-linux.sh` strips debug
  symbols from these official Linux tools (the largest size win); set
  `THREEDS2APPLE_KEEP_LLVM_UNMODIFIED=1` to keep them byte-identical.
* Project-built `3dsrecomp` (and the Windows `3dsrecomp.exe`) is stripped of
  debug symbols before embedding; the packaged launchers validate the Mach-O in
  C#, so `llvm-nm`/`llvm-objdump`/`llvm-readobj` are **not packaged**. They remain
  dev-time fallback tools for `build-gamepack.sh` when Python is unavailable.
* Official Impactor + plumesign binaries are never modified; their pinned
  SHA-256 and licences are enforced by the launcher and the release gate.

## Quick start

### Linux / WSL2 (what was tested)

```sh
# 1. toolchain: official LLVM 23.1.7 (release pins + sha256 in llvm-manifest.json).
#    Download the pinned Linux tarball, verify SHA-256, unpack anywhere (no root).
curl -fL -o /tmp/llvm-23.1.7.tar.zst \
  https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.7/LLVM-23.1.7-Linux-X64.tar.zst
echo "bfee2ae6c504a25959214f4af7bfaa7e29b4aaef54f98f59daa3385449c5baf0  /tmp/llvm-23.1.7.tar.zst" | sha256sum -c -
mkdir -p "$HOME/.local/llvm-23.1.7"
zstd -d -c /tmp/llvm-23.1.7.tar.zst | tar -xf - -C "$HOME/.local/llvm-23.1.7" --strip-components=1
export WINBUILD_LLVM_DIR="$HOME/.local/llvm-23.1.7/bin"
# Legacy: fetch-llvm-ubuntu.sh still installs the previous 21.1.8 distro packages.

# 2. prove the toolchain works in 10 seconds on a fresh machine:
tools/winbuild/build-gamepack.sh --selfcheck

# 3. build one game from 3dsrecomp-generated C (same inputs as
#    scripts/build-game-pack.sh --code-dir on macOS):
tools/winbuild/build-gamepack.sh retail-title --code-dir build/game/retail-title \
  --title-id 0004000000055E00 --jobs 16
# -> build/winbuild/packages/0004000000055E00/GamePack-0004000000055E00.dylib

# other targets:
tools/winbuild/build-gamepack.sh retail-title --code-dir build/game/retail-title \
  --title-id 0004000000055E00 --target sim
```

`tools/winbuild/build-gamepack.sh` is the cross-build driver: pass
`--code-dir build/game/<name>` (3dsrecomp output) plus the title ID; see `--help`
for `--out`, `--jobs`, `--target`, `--llvm-dir`, `--pack-bin`, `--dry-run`,
`--force` and `--no-record`.

### Windows 10/11

1. Install official LLVM 23.1.7 (SHA-256 pinned in `llvm-manifest.json`):
   `winget install LLVM.LLVM` or the MSI installer
   `LLVM-23.1.7-win64.msi` -> `C:\Program Files\LLVM\bin`.
   No Visual Studio, Windows SDK, iTunes or Apple files are needed.
2. Get a POSIX shell for the script: Git for Windows (its bundled MinGit/Bash
   is enough; the launcher already bundles one) or use WSL2 (tested path).
   From Git Bash:

   ```sh
   export WINBUILD_LLVM_DIR="$(cygpath -u 'C:\Program Files\LLVM\bin')"
   tools/winbuild/build-gamepack.sh --selfcheck
   tools/winbuild/build-gamepack.sh retail-title --code-dir build/game/retail-title \
     --title-id 0004000000055E00 --jobs 8
   ```

   The launcher can instead run the same tools directly (no POSIX shell), see
   **Native Windows command lines** below.
3. `python3`/`py` is optional: `check-gamepack.py` gives the full Mach-O report;
   without Python the script falls back to `llvm-nm`/`llvm-objdump` checks. This
   fallback is dev-only; the packaged launcher validates in C# and does not ship
   those tools.

## 3dsrecomp on the same PC (ROM -> generated C, no Mac)

3dsrecomp is a Rust CLI that upstream documents as working on Linux and Windows;
its compile step only needs a C compiler. The no-SDK trick is the same one as
above: let 3dsrecomp generate the C, and give its compile step our arm64 iOS
clang + Darwin stubs.

**Linux / WSL / macOS (host recipe, used for the task-26 end-to-end proof):**

```sh
# once per machine: Rust + a 3dsrecomp checkout at the pinned revision
# (2026-12-05: d143f2c, interface ABI 8 / generation 6; the 2026-11-15 evidence
# below was generated with df82e6e, interface ABI 5, which still runs)
git clone https://github.com/fearkov/3dsrecomp third_party/3dsrecomp
(cd third_party/3dsrecomp && git checkout d143f2c && cargo build --release)

# generate C for the user's own ROM and compile it for arm64 iOS (one step):
tools/winbuild/recomp-port.sh "ROM/a retail title.cci" build/game/retail-title-host

# then link the GamePack from that C with LLVM/LLD:
tools/winbuild/build-gamepack.sh retail-title \
  --code-dir build/game/retail-title-host/code \
  --title-id 0004000000055E00 --out build/winbuild
```

`recomp-port.sh` sets `CC=tools/winbuild/darwin-cc.sh` (adds
`-target arm64-apple-ios16.0 -nostdinc -isystem <clang resource> -isystem
<darwin-stubs>`) and `AR=<llvm-ar>` for the child 3dsrecomp, so the generated C
is compiled for iOS as 3dsrecomp writes it. Nothing Apple is involved.

**Windows (what the launcher does; no bash needed):** 3dsrecomp splits `CC` on
spaces and runs the first word as the compiler program, so set:

```bat
set CC=clang.exe --target=arm64-apple-ios16.0
set AR=C:\path\to\llvm-ar.exe
set CPATH=<repo>\tools\winbuild\darwin-stubs\include
set PATH=C:\path\to\llvm\bin;%PATH%
3dsrecomp.exe port "<user ROM>.cci" <work>\recomp --name <slug>
```

(`CPATH` gets the hand-written ISO C headers into clang's include search without
a path-with-spaces problem; clang's own `<stdint.h>` comes from its resource dir.
The launcher does exactly this in
`launcher/windows/.../LocalWinbuildPackProvider.cs`, then compiles the shim and
links the dylib with `ld64.lld.exe` using the native command lines above.)
3dsrecomp's own build on Windows needs the Rust toolchain; upstream suggests
MinGW-w64 gcc (MSYS2/WinLibs) or clang as the compiler it runs, and rustup's MSVC
target needs the Visual Studio C++ build tools. That Windows-native build has not
been executed in this environment (no Windows host) — it is the documented recipe
plus a unit-tested command construction, not a claimed Windows run.

**Evidence (2026-11-15, task-26):**

* 3dsrecomp `df82e6e` on the Linux host generated **624 files / 635 MiB of C
  (489 .c + 136 .h)** from the user's own ROM; the combined SHA-256 of all
  generated `.c/.h` files is `4a58182e96c6557a39f018152faed113fe495adeb0d24ac611eb12e130e80363`,
  **identical** to the tree the macOS VM generated from the same ROM.
* `tools/winbuild/build-gamepack.sh` on that host-generated C produced the device
  GamePack `229,999,112 B`, sha256 `8c03c33882189f810cbce2089ee20176a21900dab431402020e085d3327fbce2`
  — **byte-identical** to the task-22 pack built from the VM-generated C.
* The same fresh C also produced the x86_64 simulator pack
  (270,093,816 B, sha256 `61a1d89bafb7c92cb7fa59033821d0ca5e51d2ba5cc42217ca665d22617ae943`; the
  task-22 sim pack differs only in ld64.lld's 8-byte `LC_UUID`). That fresh pack ran in the real
  iOS Simulator shell and harness with **AOT active and 0.00% interpreted of 19,294,073
  instructions (0 fallbacks)** — see [launcher/windows/README.md](../../launcher/windows/README.md).

## Native Windows command lines (for the C#/.NET launcher)

These are exactly what the script does; the launcher can spawn them directly
with `Process.Start` and pipe logs. `<LLVM>` = `C:\Program Files\LLVM\bin`.

```bat
rem 1. compile each generated .c (parallel across cores)
%LLVM%\clang.exe -target arm64-apple-ios16.0 -O2 -ffp-contract=off -fno-math-errno -w ^
  -fPIC -fvisibility=hidden -nostdinc ^
  -isystem "%LLVM%\..\lib\clang\23\include" ^
  -isystem "<repo>\tools\winbuild\darwin-stubs\include" ^
  -I "<code-dir>" -c "<code-dir>\codeNNN.c" -o "<obj-dir>\codeNNN.o"

rem 2. archive + compile the shim (not hidden: it exports the GamePack ABI)
%LLVM%\llvm-ar.exe rcs "<obj-dir>\librecomp.a" "<obj-dir>\*.o"
%LLVM%\clang.exe -target arm64-apple-ios16.0 -O2 -fPIC -nostdinc ^
  -isystem "%LLVM%\..\lib\clang\23\include" ^
  -isystem "<repo>\tools\winbuild\darwin-stubs\include" ^
  -I "<repo>\ios\zakuro-ios\include" -DZK_GAMEPACK_TITLE_ID=0x0004000000055E00ULL ^
  -c "<repo>\ios\zakuro-ios\gamepack\zk_gamepack_shim.c" -o "<work>\zk_gamepack_shim.o"

rem 3. link the Mach-O dylib with lld's ld64 (Apple ld64 is not needed)
%LLVM%\clang.exe -target arm64-apple-ios16.0 -dynamiclib -nostdlib -fuse-ld=lld ^
  -Wl,-undefined,dynamic_lookup -Wl,-dead_strip ^
  -Wl,-install_name,@rpath/GamePack-0004000000055E00.dylib ^
  -o "<out>\GamePack-0004000000055E00.dylib" "<work>\zk_gamepack_shim.o" "<obj-dir>\librecomp.a"

rem 4. validate (or: py -3 tools\winbuild\check-gamepack.py <dylib> --target device)
rem    dev-only fallback: the packaged launcher validates in C# and does not embed
rem    llvm-nm/llvm-objdump; use the installed LLVM if you want the raw report.
%LLVM%\llvm-nm.exe -gU "<out>\GamePack-0004000000055E00.dylib"
%LLVM%\llvm-objdump.exe --macho --private-headers "<out>\GamePack-0004000000055E00.dylib"
```

For the simulator target replace the triple with
`x86_64-apple-ios16.0-simulator` and the platform flags with
`ld64.lld -arch x86_64 -platform_version ios-simulator 16.0.0 16.0.0` (the
script handles this automatically).

## Validation

`tools/winbuild/check-gamepack.py` is a pure-Python Mach-O checker (no Apple
tools): thin 64-bit dylib, expected arch, `LC_BUILD_VERSION` platform
`ios`/`iossimulator` with minos >= 16.0, install name `@rpath/GamePack-<TITLE>.dylib`,
the 10 required GamePack ABI exports, `zk_register_gamepack` still undefined,
no Zakuro runtime symbol defined in the pack, and a JSON report that also lists
every other undefined import. The build script runs it automatically (or falls
back to llvm-nm/llvm-objdump checks, dev-only). A failing check fails the build;
the packaged launchers do the equivalent Mach-O check in C# without those tools.

## Limits / open questions

* **Codegen is upstream LLVM, not Apple clang.** The Mach-O/ABI is identical and
  the undefined-symbol set matches, but the emitted machine code is not the
  same bytes. AOT correctness/performance must be validated by loading a pack
  in the simulator/device (the probe proves loading/registration, the game run
  proves execution semantics).
* **C only.** The generated code is C; no C++/Objective-C/Swift is involved and
  stubs cover ISO C only. A future C++ component would need libc++ headers and
  `-lc++` from the SDK — do not go there without a shipping review.
* **Stub coverage is demand-driven.** The real output of a retail title needs only
  `<stdint.h>` (Clang), `<string.h>` and `<math.h>`. Other games/future codegen
  may add calls; `check-gamepack.py` flags new undefined imports, and each new
  import must be either a libSystem symbol (fine, add the declaration) or a
  missing runtime dependency (not fine).
* **No code signature / no entitlement edits.** The dylib is unsigned, exactly
  like the macOS path before `scripts/package-ipa.sh`; the IPA signer
  (Impactor/Xcode) re-signs nested dylibs. Verify nested-framework re-signing on
  a real device (still an open product task, independent of this toolchain).
* **Platform metadata:** `sdk` in `LC_BUILD_VERSION` is set to 16.0 (we do not
  know the phone's SDK); dyld only checks `minos`/platform at load. `arm64e` is
  not emitted (device packs are plain `arm64`).
* **Windows-native run:** the Windows launcher compiled GamePacks with this path on
  Windows 11 for 0.1.0 (the LLVM 21.1.8 release that was current then; the commands are the same).
  The standalone `--selfcheck` on a clean Windows machine still needs only the LLVM
  installer and no Apple SDK, and is worth running for new machines.
* **Runtime symbol availability:** a symbol only resolved at `dlopen` because a
  libSystem exports it. Anything not in iOS's libSystem would make the pack fail
  to load; the probe catches this for the pack actually built.

## Licensing / redistribution checklist

* Use the **pinned official LLVM 23.1.7 release** (`llvm-manifest.json`); the
  upstream tarball/MSI SHA-256 is the source of truth and must be verified
  before use.
* The Windows payload copies clang/llvm-ar/ld64.lld unmodified from the official
  Windows release (already stripped upstream); the Linux payload embeds the same
  three official Linux tools and strips their debug symbols by default
  (permitted by Apache-2.0 WITH LLVM-exception), with
  `THREEDS2APPLE_KEEP_LLVM_UNMODIFIED=1` as the byte-identical opt-out.
* Ship `https://llvm.org/LICENSE.txt` (Apache-2.0 WITH LLVM-exception) and the
  LLVM copyright notice in both cases; the component is listed in
  `THIRD_PARTY.md`/`NOTICE`, and `Bin/llvm/LICENSE.TXT` is staged in each payload.
* Never ship ROMs, generated C, GamePacks or IPAs; never ship Apple SDK files,
  `.tbd` stubs or Xcode components.
* `3dsrecomp` is run as a build tool only (no LICENSE upstream, do not vendor);
  generated C stays under the user's gitignored `build/`.

## Files

| Path | Role |
|---|---|
| `build-gamepack.sh` | main cross-build driver (compile, archive, link, validate, optional `--pack-bin` record) |
| `check-gamepack.py` | pure-Python Mach-O/GamePack ABI validator + JSON report |
| `darwin-stubs/include/*.h` | hand-written ISO C headers replacing the SDK headers (see its README) |
| `fetch-llvm-ubuntu.sh` | legacy no-root LLVM 21.1.8 install for Ubuntu/WSL from apt packages, SHA512-verified (previous pin) |
| `darwin-cc.sh` | `$CC` wrapper that turns a host tool's C compile into an arm64-apple-ios compile with the darwin stubs (no Apple SDK) |
| `recomp-port.sh` | ROM -> generated C -> arm64 objects on Linux/WSL/macOS via 3dsrecomp + `darwin-cc.sh` (the host half of the local build) |
| `llvm-manifest.json` | pinned LLVM 23.1.7 release URLs + SHA-256 + attestation + licence facts + tool requirements |

## Launcher integration (shipped in 0.1.0)

The Windows launcher does the whole local build on the PC in
`launcher/windows/src/ThreeDsTwoApple.Launcher.Core/BuildPipeline/LocalWinbuildPackProvider.cs`;
since 0.1.0 it is the only Deploy build path (the old remote macOS Build Agent
and the preview providers are gone, and there is no feature flag to turn on):

1. `3dsrecomp.exe port <rom> <work>/recomp --name <slug>` with
   `CC=clang.exe --target=arm64-apple-ios16.0`, `AR=llvm-ar.exe`,
   `CPATH=<stubs>` and `PATH=<llvm bin>` (ROM -> C -> arm64 objects).
2. shim compile + `ld64.lld.exe` link with `-platform_version ios 16.0.0`,
   `-undefined dynamic_lookup`, `@rpath/GamePack-<TITLE>.dylib`.
3. Mach-O validation (thin arm64 dylib) and `3ds2apple-pack packages record` so
   `GameInfo.json` keeps its single schema writer.

The bundled official LLVM 23.1.7 payload is what makes this work without a Mac:
it is staged into the launcher's single-file payload, verified against the pins
in `llvm-manifest.json`, and shown as a readiness row. Tests: command
construction/environment, missing-tool errors, recompile/link failures, invalid
Mach-O rejection (`LocalWinbuildPackProviderTests`; the full launcher suite is
212 tests). See [launcher/windows/README.md](../../launcher/windows/README.md).
