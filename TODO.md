# TODO — 3ds2apple

> 2026-12-01 · v0.3.5 已发布（2026-11-30），0.3.6 尚未开始。
> 当前状态、发布数据和实验结论见 `.internal/PROJECT_HANDOFF.md`；历史版本条目已压缩归档。

## 0.3.6 — candidates（未开始）

### 0.3.6 feature candidates（2026-12-01 可行性评估；详见 `.internal/0.3.6-feasibility.md`）
- [ ] **Texture replacement MVP（P0，优先）**：pinned Zakuro 已完整支持 Citra/Azahar PNG 纹理包（CityHash64、pack.json、hash 诊断、PNG-only）；只需打开 iOS FFI 的 texture_packs、launcher 导入/推送 `Documents/Games/<TITLEID>/mods/<TITLEID>/textures`、per-game 开关与 UI；约 8–12 人日（2 周），风险低。
- [ ] **Decrypted CIA 基础游戏（P0/P1）**：运行时 `Title::load` 与 3dsrecomp 已支持 decrypted CIA；需补 pack CLI CIA 解析、launcher/app 扩展名与 GameInfo/schema/UI、docs/tests；约 5–10 人日（1–2 周）；加密 CIA 不支持（不引入 keys）。
- [ ] **DLC MVP（P1，数据型）**：运行时 `Config.dlc` 已支持 decrypted DLC CIA；需 launcher 关联/推送、iOS FFI/config、GameInfo schema；约 8–12 人日（2 周）；需 per-title 验证与 low32 匹配修正。
- [ ] **Game updates（P2）**：运行时支持 update CIA，但 update ExeFS 是完整更新后代码，必须重编 GamePack 并放宽 build-game-pack 的 00040000 title ID；约 15–25 人日（3–5 周），与一 ROM 一 GamePack 冲突，建议 0.4.x 单独 minor。

### Runtime / GPU draw path
- [ ] C6 restructure: attribute fetch only where the scene is vertex-bound; limit/dedupe
      attribute shader variants; integrate with C3 pre-creation/pipeline persistence; re-run a
      same-scene A/B before any default-on decision. Evidence: verification-0.3.5/S-RESULTS.md.
- [ ] C3 B-only follow-up: record the first-use blend-approximation transient on video and reboot
      the device for a strict cold test; if revisit A, make it cover blend-Some draw keys.
      Current C matrix: A NO-GO, B partial (inline=0, first-use max −25%), A+B NO-GO.
- [ ] C2 SKIP_HOST_CAPTURE / C5 MERGE_PASSES+DEDUPE_CAPTURE candidates remain env-gated default
      off after the 0.3.5 S/C work; re-measure only with a vertex/command-path change.
- [ ] Keep 0014–0020 all default off and out of Release "what's new" until a default-on A/B wins.

### Build / launcher pipeline
- [ ] macOS local-AOT cache cold overhead is +3.18~3.76% (target was <2%); profile batch hashing /
      header digest reuse or document it as an accepted tradeoff (THREEDS2APPLE_CC_CACHE=0 exists).
- [ ] Measure the Windows `3ds2apple-cc` helper warm/cold on the Windows VM (0.3.5 shipped it
      based on unit/selftest evidence; a native AOT warm-build number would strengthen release notes).
- [ ] **0.3.6 unified dependency upgrades（用户决定）**：LLVM/LLD（当前 23.1.6 是 upstream latest，先重新验证/刷新 pin，发布更新版本再升级）；Avalonia 12.2.0（#6/#7）；SkiaSharp 4.158.0（#8/#9）；sha2 0.11.3（#10/#11）；Zakuro v0.2.33（rebase 0001–0020 + 全量 A/B）。Actions/Cargo/NuGet 测试包已是最新。
- [ ] Dependabot #6–#11 对应上述升级；0.3.6 统一处理，不合并进 0.3.5 补丁线。无 .NET 漏洞；RustSec/cargo-audit 未跑。Report: `.internal/DEPENDENCY-AUDIT-2026-12-01.md`.
- [ ] Keep macOS/Windows VM disks/ISO/seed/OVMF and the task21 toolchain; clean only VM temp dirs.

### Quality / release
- [ ] Optional 0.3.4 M1 UI automation leftovers (10 min): remaining skin-lock a11y ids and the
      diagnostics Copy path/summary clipboard rows.
- [x] issue #1 closed: a Bilibili user verified macOS launcher build/sign/install/data push/game
      launch on a real Mac + iPhone; macOS launcher remains documented as a developer preview.
- [ ] Release prep for 0.3.6: version bump, shell build, three-platform builds, Windows native
      self-test, macOS selfcheck, Linux payload, assemble/verify, device acceptance, docs/press.
      Any tag/Release/asset upload needs explicit user approval.

## Remaining, requires emulator-core work (not UI-only)

- [ ] Game manual viewer (requires manual documents and a viewer).
- [ ] Amiibo loading/simulation (NFC/amiibo service in the emulator core).
- [ ] Simulated blow/microphone input (microphone capture into the HLE).
- [ ] Camera source/flip settings (camera emulation layer).
- [ ] Network / online multiplayer and Web API settings (network service layer).
- [ ] CPU JIT / shader JIT / RPC / LLE module settings (project is AOT-only by design; these would
      require a different execution architecture).
- [ ] Fractional-speed parity with a reference emulator (e.g. 150%): the runtime supports fixed
      1x–4x and true unlimited speed; fractional speeds need scheduling work. This is a
      reference emulator feature, not a small UI change.
- [ ] AirPlay external-display layout options: iOS owns external display presentation; the app does
      not expose a custom external-screen UI.
- [ ] Hide 3DS images from the Android gallery: Android-only; no iOS equivalent.

## Optional / future UI polish

- [ ] In-game menu artwork/skin theming (the current menu intentionally follows the iOS system
      appearance; the user requested no game header).
- [ ] Cheat code manager enhancements (the 0.3.3 Cheat code manager covers import/load; optional UI
      polish only if users ask).
- [ ] Controller skin editing in the app (out of scope until the import/render experience is final).

## Done / archived

- **0.3.5 (released 2026-11-30)**: Windows `3ds2apple-cc` object cache; Linux AOT cache 2048 MB
  cap + LRU; macOS local-AOT object cache (warm ~5 min → ~45 s, cold +3–4%); dependency/CI batch;
  docs/press 0.3.5; runtime 0016–0020 all default off (C6/C3 negative results archived).
- **0.3.4 (released 2026-11-30)**: skin list thumbnails/badges/detail preview; diagnostics export;
  Linux AOT object cache; macOS single-game IPA ditto level-1; GPU vertex shading default from 0.3.3.
- **0.3.3 (released 2026-11-29)**: Delta/Manic skin import/render, Cheat code manager, GPU vertex
  shading default, unlimited speed/update channel/hotkeys/per-game overrides.
- **0.3.2/0.3.1/0.3.0**: issue #2 texture-copy/drawableSize fix; .32a GameCatalog fix; Linux launcher
  and Linux local AOT.
- **TODO-before.md review (2026-11-30)**: 0.2.0-era file merged here and deleted; implemented items
  above, remaining items are the emulator-core list.
