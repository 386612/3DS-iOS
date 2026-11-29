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
- [ ] Touch tap matrix: re-test with WDA and a user hand test; confirm tap/long-press/
      drag semantics on the lower screen and fix the touch map only if the event
      layer (not the game UI) is at fault.
- [x] Skin list UX: thumbnail previews (44x72 async, NSCache, placeholder and
      fade-in), iPhone/iPad + portrait/landscape badges and a large detail preview.
- [ ] Press media kit: refresh to 0.3.3 capabilities (docs work already planned).
- [x] macOS real-device issue #1 diagnostics path: device model/GPU/iOS build in
      the report, issue summary, Copy diagnostics path/summary rows and a shorter
      privacy note; external report collection still pending.

### B. Runtime efficiency, second wave
- [ ] Re-baseline 0.3.4 with the 0.3.3 defaults (GPU vertex shading on) on the fixed
      heavy scene and a multi-scene loop, same temperature band as 0.3.3 evidence.
- [ ] Hunt the remaining runtime hot spots: texture copy/upload, presenter submit and
      frame pacing, audio/IO wakes; target stable 60 FPS in the heavy scene at high
      device temperature or a p95 frame-time improvement of at least 10%.

### C. Build/compile pipeline, second wave
- [ ] AOT compile is ~96% of build time: investigate parallel C compilation, cache
      reuse for identical ROM/config, and compiler flag trade-offs; target at least
      20% shorter warm build without hurting runtime performance.
- [ ] macOS single-game IPA ROM compression alignment with the Windows/Linux Fastest
      path (P0-A leftover).

### D. Release 0.3.4
- [ ] Full gates: host selfchecks, three-platform launchers, Windows native self-test,
      macOS selfcheck, Linux payload self-test, device acceptance, verify-release.
- [ ] Docs/README/pages/media kit and release notes for 0.3.4; release only after
      explicit user approval.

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
