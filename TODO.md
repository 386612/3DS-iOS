# Project TODO

This file tracks behaviour seen in the reference emulator that 3ds2apple does
not support yet, plus the current release plan. Only layout and interaction
ideas from the reference emulator were studied; no GPL code or text is copied,
and no game assets are stored in the repository.

## 0.3.3 — implemented (2026-11-29)

- [x] Controller skin import and rendering (ManicSkin / DeltaSkin): ZIP + info.json
      validation, PDF/PNG artwork renderer, skin-driven virtual-control geometry,
      skin screen rectangles with holes and touch mapping, import/list/detail UI,
      Open in 3ds2apple import queue, skin artwork mode fixed screen layout.
- [x] GPU vertex shading on by default (one-time migration; Settings toggle kept as
      fallback): fixed heavy scene went from about 36 FPS to 60 FPS with unchanged
      picture on the test device.
- [x] Launcher export speedups: .32a ROM entry at level-1 deflate, single-game IPA
      ROM at Fastest on Windows/Linux, AOT retry skips the repeated ROM SHA-256,
      per-stage millisecond timings.
- [x] Fixes: controller-skin list availability label, macOS launcher universal
      release build.
- [x] Cheat code manager: user-supplied Citra/Azahar text files per title,
      managed in Settings → Cheats and the in-game menu; runtime effect is
      verified by the user.

## 0.3.4 — planned (leftovers from 0.3.3 + second efficiency wave)

### A. 0.3.3 leftovers / polish
- [x] Landscape in-game menu skin lock: verified the notice/disabled rows already
      follow the live orientation (the 0.3.3 QA screenshot was taken with artwork
      off); added a QA accessibility identifier only.
- [x] Touch tap matrix: WDA re-test shows the touch layer works (map zoom tap
      62-63%, drag pan 58.9%, long press); the weak Select-menu taps are the empty
      early save grid (no selectable items), not the touch layer. User hand test
      remains a nice-to-have, no code change needed.
- [x] Skin list UX: thumbnail previews (44x72 async, NSCache, placeholder and
      fade-in), iPhone/iPad + portrait/landscape badges and a large detail preview.
- [x] Press media kit: refreshed to the 0.3.4 capabilities (2,473,505 B,
      sha256 c6f70739…; images unchanged from 0.3.3).
- [x] macOS real-device issue #1 diagnostics path: device model/GPU/iOS build in
      the report, issue summary, Copy diagnostics path/summary rows and a shorter
      privacy note; external report collection still pending.

### B. Runtime efficiency, second wave
- [x] 0.3.4 runtime baseline with the 0.3.3 defaults: field run 6.90-6.94 ms / p95
      7.49-7.52, GPU exec 13.5 ms (draw 85.6%), menu 6.26-6.44, dialogue 7.25-7.29;
      GPU on holds 32-33 C versus 36.5-37 C with the old CPU path.
- [x] Hot-spot hunt: draw is 85.6% of GPU exec; fragment about 4.5 ms (texture
      about 1.5 ms); doubling render scale does not raise draw, so fill rate is not
      dominant; zero-build switches cannot reach 10%. The two env-gated patches
      (decoded inputs / skip host capture) gave no measurable win in this scene
      (skip capture: GPU exec -2.0%, readback 0.35 ms to 0, app p95 unchanged), so
      they stay off by default; reaching 10% needs the vertex/command and pipeline
      translation directions (0.3.5).

### C. Build/compile pipeline, second wave
- [x] AOT compile speed: generated-C object cache in the Linux launcher - ROM-A
      stock 189.05 s vs warm 6.31 s, ROM-B 296.57 s vs warm 10.20 s (-96%), cold
      cost +1.7%/+0.7%, GamePack sha identical to the 0.3.3 baseline.
- [x] macOS single-game IPA ROM compression aligned (ditto level 1): export about
      7% faster for about 0.5-2% more IPA size.

### D. Release 0.3.4
- [x] Full gates: host selfchecks, three-platform launchers, Windows native self-test,
      macOS selfcheck, Linux payload self-test, device acceptance, verify-release.
- [x] Docs/README/pages/media kit and release notes for 0.3.4; released as v0.3.4
      on 2026-11-30 after explicit user approval.

## 0.3.5 — planned (2026-11-30)

Theme: **runtime second wave + build-cache maintainability + release hygiene**.
Plan: `.internal/0.3.5-plan.md`. Evidence: `/mnt/data/3ds2apple/perf-0.3.4/` and
`/mnt/data/3ds2apple/verification-0.3.4/G-EXPERIMENTS.md`. No CPU JIT/Interpreter
fallback is allowed; all runtime work stays AOT.

### A. Runtime: GPU draw / vertex-command / pipeline translation (P0)
- [x] C6 stage-1 gate (0016 probe + 0017 NO_VERTEX on the 0.3.5 experiment shell):
      PASS strongly — 1,695,744 raw draws 100% feasible, unique attribute layouts
      21, registers max 9/arrays max 3; Q1b FLAT draw 5.23 ms → Q1c 1.23 ms
      (−76.5%), exec 9.00→4.80, App p95 11.95→7.25. Report:
      `verification-0.3.5/P-Q-RESULTS.md`. Go/no-go for 0018 = GO.
- [x] C6 stage-2 0018 plumbing smoke: PASS (R matrix, verification-0.3.5/
      R-RESULTS.md): bind cost draw p95 −0.42% (≤3%), exec p95 0.0%, App p95 0.0%,
      3,161,457 draws/binds (1.0/draw, max 3), 31 layouts, 0 fallback/failure,
      probe 100%/layouts 21/registers 9/arrays 3, visual equivalence PASS. R2 cold:
      +2.44 MB pipeline cache, 31 layouts/32 fetch pipelines, compile max 65.2 ms,
      inline max 31 ms, first-use spikes 211/127/81 ms.
- [x] C6 stage-3 0019 attribute shader: implemented + merged main
      (`1d97483`; patch `055684da…`) and verified (207 unit tests), but the S
      matrix (verification-0.3.5/S-RESULTS.md) is **NO-GO for default on**:
      S1w steady-state draw p95 +0.68% (target −5…−15%), GPU exec p95 0.0%,
      App p95 −5.4% (noise), correctness/visual PASS but no measurable win in
      this scene; cold start FAIL (true first compile 50.8 s total / max 2.5 s,
      2.31 s single-frame spike, cache +3.56 MB > budget; app-cold first-use
      spike 464 ms vs R2 211 ms, zk p99 94.5 vs 81.0). Keep 0019/0020 env-gated
      default off (experiments only); no default change in 0.3.5.
- [ ] C6 restructure (0.3.6+): attribute fetch only for vertex-bound scenes,
      limit/dedupe attribute shader variants, integrate with C3 precreation, then
      re-run a same-scene A/B before considering any default; otherwise record
      "no steady-state win + high cold cost".
- [x] C3 first-use pipeline stall: C matrix done (verification-0.3.5/
      C-RESULTS.md): A PRECREATE is NO-GO (32/32 generic pipelines took 8,474 ms
      >2 s, dynamic.blend=false so pre-created set was not hit, first frame
      +8.38 s); B NO_INLINE_COMPILE is partial (base 4/4 in 94 ms, inline=0,
      avoided=272, first-use max −25% vs −30% target, zk p99 worse 90.3 vs 59.9,
      blend-approximation transient not captured); A+B NO-GO. 0020 stays
      env-gated default off as an experiment; no default change in 0.3.5. Future
      (0.3.6): record the transient and reboot for a strict cold test; if A is
      revisited it must cover blend-Some draw keys.
- [x] C2/C5 re-validation under GPU shading (same shell/scene, QA P/Q):
      C2 skip-host-capture exec −1.5%, readback 0.34→0, App p95 unchanged;
      C5 MERGE_PASSES+DEDUPE_CAPTURE exec −3.2% / draw −1.5%, other switches flat.
      All remain default off; C5 is a low-risk candidate only after 0018 A/B.
- [x] Measurement contract: same-temperature, app-total p95 primary; P5 vs 0.3.4
      consistency PASS (exec 13.54 vs 13.50, draw 11.39 vs 11.55, App p95 16.65).
      Do not compare absolute values across different scenes.

- [x] Touch-link manual check: user confirmed on device that the empty
      "请设置道具" item grid not moving the selection frame is normal game
      behaviour (cross-checked on Azahar too), not a touch bug. No code change;
      the touch layer was already validated by the field map zoom/drag matrix.

### B. Build/compile pipeline: cache maintenance (P0)
- [x] Linux local-AOT generated-C object cache GC/limit: configurable
      THREEDS2APPLE_CC_CACHE_MAX_MB (default 2048, 0 = no cap), LRU prune after a
      successful build, entries/bytes logged, in-progress temp files untouched,
      cache errors fall back to a real compile; tests added. Merged main ad7dc6a.
- [x] Windows native AOT `3ds2apple-cc` helper: .NET 10 self-contained single-file
      R2R (17,253,023 B), same key scheme (source/clang/deps/flags), atomic
      write, fallback to real compile, stats; Windows zip 154,107,027 B (+5.32%,
      under the 15 MB threshold), verify-release 7/0/2, no vulnerable packages.
      Merged main ad7dc6a.
- [x] macOS local AOT cache (task-29, merged main `dd93d46`): POSIX sh
      CC wrapper in scripts/build-recomp-ios.sh + aot-common helpers, cache under
      build/aot-cache/<game>, SDK identity + generated-C/header/flags key,
      atomic write, fallback, LRU/cap, openssl-first hashing, ZERO_AR_DATE for
      byte-identical archives. VM (Mario ROM, quiet host): warm 300.77→43.73 s
      wall / −90.6% compile, cold +3.18~3.76% (target <2% missed, documented,
      disable via THREEDS2APPLE_CC_CACHE=0), archive sha identical.
      aot-cache selfcheck 16/0, aot 49/0, perf 531/0, release 70/70.

### D. Dependency maintenance (audited 2026-11-30)

- [x] GitHub Actions bump (checkout v7.0.1, configure-pages v6.0.0,
      upload-pages-artifact v5.0.0, deploy-pages v5.0.1) + Dependabot config
      (github-actions/nuget/cargo weekly); merged main fea615e. Needs one CI/Pages
      run on the next push to validate.
- [x] Cargo lock patch/minor updates applied and tested: builder 11/79/16 tests
      pass, devpush 1/1 pass; merged main fea615e.
- [x] Test-only NuGet bump (xunit 2.9.3, runner.visualstudio 4.0.1,
      Microsoft.NET.Test.Sdk 18.12.0) applied; dotnet test 340/340 pass; merged
      main fea615e.
- [ ] Defer: Avalonia 12.2.0 (0.3.6 evaluation), SkiaSharp 4.x (major, 0.3.6+),
      sha2 0.11 (major, not needed), Zakuro upstream rebase (0.3.6+).
- [x] Audit: no vulnerable .NET packages; pinned toolchain deps (LLVM/MoltenVK/
      Xcode/plumesign/idevice/zakuro) intentionally frozen. Details in
      `.internal/DEPENDENCY-AUDIT-2026-11-30.md`.

### D. Dependency maintenance (audited 2026-11-30)

- [x] GitHub Actions bump (checkout v7.0.1, configure-pages v6.0.0,
      upload-pages-artifact v5.0.0, deploy-pages v5.0.1) + Dependabot config
      (github-actions/nuget/cargo weekly); merged main fea615e. Needs one CI/Pages
      run on the next push to validate.
- [x] Cargo lock patch/minor updates applied and tested: builder 11/79/16 tests
      pass, devpush 1/1 pass; merged main fea615e.
- [x] Test-only NuGet bump (xunit 2.9.3, runner.visualstudio 4.0.1,
      Microsoft.NET.Test.Sdk 18.12.0) applied; dotnet test 340/340 pass; merged
      main fea615e.
- [ ] Defer: Avalonia 12.2.0 (0.3.6 evaluation), SkiaSharp 4.x (major, 0.3.6+),
      sha2 0.11 (major, not needed), Zakuro upstream rebase (0.3.6+).
- [x] Audit: no vulnerable .NET packages; pinned toolchain deps (LLVM/MoltenVK/
      Xcode/plumesign/idevice/zakuro) intentionally frozen. Details in
      `.internal/DEPENDENCY-AUDIT-2026-11-30.md`.

### C. Quality / release
- [x] 0.3.4 M1 leftover automation gaps: no code change needed for 0.3.5; the
      two 10-minute UI re-tests stay optional (skin-lock a11y ids + diagnostics
      clipboard rows).
- [x] Media kit / docs refresh (docs task-36, `c643966`): README 4 languages,
      docs EN/ZH, press and media-kit updated to 0.3.5 with the three cache
      capabilities, new asset sizes/SHA/downloads; media-kit 2,473,861 B sha
      `08ad1ca5…`; no commercial game names; no stale 0.3.4 values.
- [x] Version bump 0.3.5 (`4bad829`) and shell pin (`1d51e9c`): shell 7,376,336 B
      sha `b0350744…`, version 0.3.5 build 1, package 0.3.5.
- [x] Release candidate built and gated (out/release/v0.3.5): Windows
      154,147,101 B sha `39e0f60e…`, macOS 5,557,478 B sha `661b32fc…`, Linux
      204,853,102 B sha `d0dfb278…`; Windows native self-test 33 PASS/0/0 (log
      kept), macOS launcher selfcheck 213/213, Linux payload self-test OK,
      assemble+verify **34 passed/0 failed/0 skipped**; device acceptance on
      iPhone 10,3: app 0.3.5 build 1 installed, 2 games preserved, library and a
      game boot verified; release notes at out/release/release-notes-0.3.5.md.
- [x] **v0.3.5 published (2026-11-30)**: main pushed `41fd24d`, annotated tag
      `v0.3.5` (`984bbae`), GitHub Release **Latest** at
      https://github.com/HFYKratos/3ds2apple/releases/tag/v0.3.5 with the three
      assets; remote SHA-256/size verified against local (Windows 154,147,101 B
      `39e0f60e…`, macOS 5,557,478 B `661b32fc…`, Linux 204,853,102 B
      `d0dfb278…`); CI + Pages success, online EN/ZH/press show 0.3.5 and the
      media-kit download sha `08ad1ca5…`; release notes match §2.12 format.

## Remaining, requires emulator-core work (not UI-only)

- [ ] Game manual viewer (requires manual documents and a viewer).
- [ ] Amiibo loading/simulation (NFC/amiibo service in the emulator core).
- [ ] Simulated blow/microphone input (microphone capture into the HLE).
- [ ] Camera source/flip settings (camera emulation layer).
- [ ] Network / online multiplayer and Web API settings (network service layer).
- [ ] CPU JIT / shader JIT / RPC / LLE module settings (project is AOT-only by
      design; these would require a different execution architecture).
- [ ] AirPlay external-display layout options: iOS owns external display
      presentation; the app does not expose a custom external-screen UI.
- [ ] Hide 3DS images from the Android gallery: Android-only; no iOS equivalent.

## Optional / future UI polish

- [ ] In-game menu artwork/skin theming (the current menu intentionally follows
      the iOS system appearance; the user requested no game header).
- [ ] Reference-emulator percentage speed limit (e.g. 150%). The runtime supports
      fixed 1x-4x and true unlimited speed; fractional speeds need scheduling work.
- [ ] Controller skin editing in the app (out of scope until the import/render
      experience is final).

## TODO-before.md review (2026-11-30)

The untracked `TODO-before.md` was the 0.2.0-era planning file. Reviewed and
merged/closed here:
- Implemented in later releases: Delta/Manic controller skin import and
  rendering (0.3.3), cheat code manager (0.3.3), GPU vertex shading default
  (0.3.3), unlimited-speed/update-channel/hotkeys/per-game overrides (0.2.0).
- Still open: manual viewer, Amiibo, microphone, camera, network/online, CPU/LLE
  module settings, AirPlay external display, Android-only gallery hiding — all
  already listed in "Remaining, requires emulator-core work (not UI-only)" or
  "Optional / future UI polish" above.
- Nothing new needed to be added; `TODO-before.md` was deleted to keep a single
  TODO. History stays in git.