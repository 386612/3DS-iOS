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
- [ ] Press media kit: refresh to 0.3.3 capabilities (docs work already planned).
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
