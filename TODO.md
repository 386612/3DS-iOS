# TODO — 3ds2apple

> 2026-12-02 · 0.4.0 已发布（GitHub Latest）；**0.4.1 迭代进行中**（版本 0.4.1：A 启动器版本检查与更新 / B 游戏更新完整性 / D 纹理包工具 / DLC MVP）。
> 当前状态、发布数据和实验结论见 `.internal/PROJECT_HANDOFF.md`；历史版本条目已压缩归档。

## 0.4.1 — in progress（2026-12-02 用户确认）

> 执行计划与任务板：`.internal/0.4.1-iteration-plan.md`；范围 A+B+D+DLC。

- [ ] **A 启动器版本检查与更新（三平台）**：GitHub Releases、semver、稳定/预发布、离线/限流/无 token 降级、资产 SHA256/平台校验、下载落盘、重启更新/回滚、不运行中自替换。
- [ ] **B 游戏更新完整性**：macOS 本地 AOT update 构建 + 三平台 update UX；AOT-only 拒绝解释器 fallback；多 title 验证。
- [ ] **D 纹理包工具/覆盖率**：runtime 覆盖率诊断（patch 0029）+ launcher 报告/UI 工具。
- [ ] **DLC MVP（数据型）**：runtime FFI/Config.dlc（patch 0028）+ launcher 导入/关联/推送/GameInfo + iOS App 发现/UI + per-title 真机验证。
- [ ] **QA0**：ROM 解压/解密/转格式与命名规范（base/update/dlc；英文名+base/update/dlc）。
- [ ] **QA1/QA2**：桌面启动器更新验收、真机 B/DLC/D 验收。
- [ ] **DOCS**：四语 README/docs/press/release notes 文案。
- [ ] **RELEASE**：版本 0.4.1 构建/发布门（tag/Release/上传需用户明确同意）。

## 0.5.0 — planning（0.4.1 之后）

> 详见 .internal/0.5.0-iteration-plan.md；优先级待用户确认。

- [ ] **启动器版本检查与更新（P0）**：三平台 launcher 查询 GitHub Releases、semver 比较、提示/引导更新；资产 SHA256/平台/架构校验，不在运行中自替换；支持离线/限流/预发布降级。验收：最新/落后/离线/限流/预发布五状态 + 三平台构建。
- [ ] **游戏更新完整性（P1）**：补齐 macOS 本地 AOT update 构建与更新 UI；多 title update 验证；保持 Windows/Linux 现有能力。
- [ ] **兼容性/性能矩阵（P1）**：更多大型游戏真机验收（用户自有 ROM），记录内存/首启/帧率/AOT fallback；不承诺未验证作品。
- [ ] **DLC MVP（P1/P2，范围待定）**：decrypted DLC CIA 导入/关联/推送/加载；runtime Config.dlc 已有，需 launcher+iOS+GameInfo+per-title 验证。
- [ ] **纹理包工具/覆盖率（P2）**：更多 pack 格式/覆盖率诊断；可选 HD font atlas 转换；不降低 0023–0026 安全回退。
- [ ] **Emulator core 大项（P3，独立评估）**：Amiibo、麦克风、摄像头、网络等，暂不塞进 0.5.0。

## 0.3.6 — done（内容已随 0.4.0 发布；以下保留为历史记录）

### 0.3.6 feature candidates（2026-12-01 可行性评估；详见 `.internal/0.3.6-feasibility.md`）
- [ ] **Texture replacement MVP（P0，优先）**：runtime/FFI merged `2cff607`；三平台 launcher 导入/存储/push/UI merged `3126fa2`；**data-dir push fix** `48343d9`（runtime data_dir=`Documents/data/<TID>`，不是 Games）；设备 0.3.6 已确认 synthetic pack 被 runtime 读取（`texture pack ... 1 pictures`）；剩真实匹配 pack 的视觉替换/回退/性能 QA。
- [x] **Decrypted CIA 基础游戏（P0/P1）已完成**：iOS shell `GameRom.cia`；builder/pack + 三平台 launcher merged `0cfb664`；用 3DSFormat（Wine+.NET 4.8）把 CCI 转出 decrypted CIA；launcher CLI 本地 AOT 438s、`.32a` 导出/导入；设备 0.3.6 安装后启动 `GameRom.cia`，AOT 110732 entry points/0 fallbacks/0 interpreted，GPU 60fps；加密 CIA 仍拒绝。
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
- [x] Avalonia 12.2.0 merged main `6c2f760`（dotnet build 0 警告/0 错误、Core 340/340 Debug、Xvfb UI smoke OK）。
- [x] sha2 0.11.3 merged main `6c2f760`（builder workspace 106 tests、devpush 11 tests）。
- [ ] SkiaSharp: **blocked** — Avalonia.Skia 12.2.0 仍 pin SkiaSharp 3.119.4；4.158.0 混搭 managed/native 会崩 UI，无上游支持，暂保持 3.119.4，等 Avalonia 支持 4.x 再升。
- [ ] LLVM/LLD: 当前 23.1.6 已是 upstream latest（2026-11-17），无更新版本可升；只重新验证 pin/checksums，等 24.x 发布再升级。
- [x] Zakuro v0.2.33: rebase 0001–0020 完成并合并 main `6988029`；19 patches strict apply + cargo checks/tests（209 passed）通过；后续 shell/device A/B 随 0.3.6 验收。
- [x] Avalonia #6/#7 与 sha2 #10/#11 已由升级提交取代（可关闭）；SkiaSharp #8/#9 暂缓（Avalonia pin）；0.3.6 统一处理，不合并进 0.3.5 补丁线。无 .NET 漏洞；RustSec/cargo-audit 未跑。Report: `.internal/DEPENDENCY-AUDIT-2026-12-01.md`.
- [ ] Keep macOS/Windows VM disks/ISO/seed/OVMF and the task21 toolchain; clean only VM temp dirs.

### Quality / release
- [ ] Optional 0.3.4 M1 UI automation leftovers (10 min): remaining skin-lock a11y ids and the
      diagnostics Copy path/summary clipboard rows.
- [x] issue #1 closed: a Bilibili user verified macOS launcher build/sign/install/data push/game
      launch on a real Mac + iPhone; macOS launcher remains documented as a developer preview.
- [x] Release prep for 0.3.6 (local only): version 0.3.6/shell build done; Windows/macOS/Linux assets assembled at
      `/mnt/data/3ds2apple/release-0.3.6`；verify-release **33/0/0**（含 Windows native **35 PASS/0 FAIL/0 WARN**、macOS 224/224、
      Linux payload OK）；设备 CIA 验收 + synthetic 纹理包加载通过。纹理真实视觉 QA/doc/press 可作为发布前补充。
      **任何 tag/Release/asset upload 仍需用户明确批准。**

## Remaining, requires emulator-core work (not UI-only)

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

## 0.4.0 — 大版本（规划中；不急于发布）

- [x] **ROM mmap / 流式加载（0.4.0 最终 payload 三游戏 PASS）**：Plan A patch 0021 + 多窗口 patch 0022 merged；最终 shell 7,399,535 B sha256 53025a88…，launcher tar c0254448…。QA task-58：安装/大 ROM hash 修复/jetsam/MHXX 带包 >10min/多窗口/AOT 0 fallback/60fps 全 PASS；Mario/Zelda 冒烟 PASS。纹理命中率仍 0.65%，task-59 修复映射；评估见 .internal/0.3.7-rom-mmap-evaluation.md。
- [ ] **启动器版本检查与更新（P1）**：三平台 launcher 启动/设置页查询 GitHub Releases 最新版本（HTTPS），做 semver 比较，显示当前/最新版本并可打开 Release 页面；更新包下载需校验 release asset SHA256、平台/架构、可选签名/哈希，禁止运行中直接替换自身；支持稳定/预发布通道、跳过版本、离线/无 token/API 限流降级；Windows/Linux/macOS 分别实现更新落盘、重启与回滚。iOS app 已有 UpdateChecker 可复用语义，不直接复用代码。验收：最新/落后/离线/限流/预发布五状态、下载校验失败提示、三平台构建。
