# TODO — 3ds2apple

> 2026-12-02 · **0.4.1 已发布（GitHub Latest）**——tag `v0.4.1`，三资产 + 四语文档/Pages/press 已上线；0.5.0 planning 待用户确认范围。
> 当前状态、发布数据和实验结论见 `.internal/PROJECT_HANDOFF.md`；历史版本条目已压缩归档。

## 0.4.1 — released（2026-12-02）

> 已发布 tag `v0.4.1`：https://github.com/HFYKratos/3ds2apple/releases/tag/v0.4.1；发布提交 `13e5f55`。执行记录见 git 历史与 GitHub Release（旧计划文档已随版本清理删除）。

- [x] **A 启动器版本检查与更新（三平台）**：GitHub Releases、semver、稳定/预发布、离线/限流/无 token 降级、资产 SHA256/平台校验、下载落盘、重启更新/回滚、不运行中自替换。
- [x] **B 游戏更新完整性**：macOS 本地 AOT update 构建 + 三平台 update UX；AOT-only 拒绝解释器 fallback；多 title 验证。
- [x] **D 纹理包工具/覆盖率**：runtime 覆盖率诊断（patch 0029）+ launcher 报告/UI 工具。
- [x] **DLC MVP（数据型）**：runtime FFI/Config.dlc（patch 0028）+ launcher 导入/关联/推送/GameInfo + iOS App 发现/UI + per-title 真机验证。
- [x] **QA0**：ROM 解压/解密/转格式与命名规范（base/update/dlc；英文名+base/update/dlc）。
- [x] **QA1/QA2**：桌面启动器更新验收、真机 B/DLC/D 验收。
- [x] **DOCS**：四语 README/docs/press/release notes 文案。
- [x] **RELEASE**：版本 0.4.1 构建/发布门（tag/Release/上传需用户明确同意）。

## 0.5.0-beta1 — in progress（2026-12-02 用户确认）

> 版本：开发期 0.5.0-beta1，功能完成后正式发布 0.5.0。计划与任务板：`.internal/0.5.0-iteration-plan.md`。
> 主题：iOS 设置菜单扩充（参照 Azahar 功能面，UI 沿用现有风格）；排除项见计划文件。

- [x] ~~启动器版本检查与更新~~（已在 0.4.1 发布）
- [x] ~~游戏更新完整性~~（已在 0.4.1 发布）
- [x] ~~DLC MVP（数据型）~~（已在 0.4.1 发布）
- [x] ~~纹理包覆盖率诊断~~（已在 0.4.1 发布）

### 0.5.0 候选（用户 2026-12-02 要求记录）

- [ ] **兼容性/性能矩阵（P1）**：更多大型游戏真机验收（用户自有 ROM，不承诺未验证作品）；每款记录内存峰值/首启时间/帧率/AOT entry points/0 fallback；扩展 `verification-*/` 证据格式与 QA 清单。预估 5–10 人日，依赖设备与 ROM。
- [ ] **zk_perf 计数拆分（P2，gpu）**：把 `zk_perf`/`zk_recompiled_status` 的 interpreted% 拆成 fallbacks / uncovered（entry 表无入口）/ declined 三类独立计数，免人工确认口径；必要时给 QA 门限提供独立字段。
- [ ] **iOS GamePack hints 收集与重建（P2，gpu）**：iOS `config.linked` 路径接入 hints 收集（当前 `loader.rs` 仅 desktop/swap 分支设置 `system.hints`），builder 用 `3dsrecomp hints` 合并重建 pack，消除热 title 未被覆盖代码的解释执行（可能小幅提帧）；需真机 A/B 与 AOT-only 门复核。
- [ ] **纹理包工具后续（P2）**：更多 pack 格式支持/覆盖率诊断增强、可选 HD font atlas 转换；不降低 0023–0026 安全回退语义；launcher 覆盖率详情与 runtime schema 保持对齐。
- [ ] **Emulator core 大项（P3，独立评估）**：Amiibo、麦克风、摄像头、网络等，暂不塞进 0.5.0。

### 设置菜单扩充（参照 Azahar 功能面；2026-12-02 用户提出）

> 参考截图：本地 `setting_layout/`（gitignore，含游戏封面等素材，不入库；实现完成后可删）。
> **明确排除**：Network/在线功能、Cardboard VR、Artic Base 服务、LLE 模块、CPU JIT / 解释器兜底（AOT-only 硬规则）、
> 布局菜单中的「大屏幕占比」与「屏幕间隔」、3DS 图片相册（Android-only，已从 TODO 删除）。
> 要求：增加功能面，但 UI 必须沿用现有 iOS 分组设置风格；Amiibo 入口放游戏内菜单。

- [ ] **阶段 1 盘点与设计**：按截图逐项对照现有设置，产出「已存在 / 仅需 UI / 需 runtime FFI / 需 emulator-core / 排除」映射与子菜单截图清单。
- [ ] **阶段 2 App 侧设置扩充**：布局（小屏幕位置、宽高比、自定义布局不透明度、背景色、Layouts to Cycle、纵向布局、副屏布局开关）、图形（整数缩放已有/线性过滤、纹理工具、立体 3D 侧并排选项、高级项）、系统（资料/时钟显示项）、游戏手柄（自动映射、按钮/热键/组合键子页）、调试（日志刷新、AOT/性能项归并）、游戏内菜单（Amiibo 入口、锁定侧滑菜单、快捷切换）。
- [ ] **阶段 3 runtime/FFI 支持**：系统资料（区域/国家/语言/时钟类型/生日）、图形采样覆盖、摄像头图像源——按 gpu 评估后分批排期。

**可行性评估结论（2026-12-02，基于 pinned Zakuro 14e5786 架构审计）**
- ✅ 可做（App 侧）：布局小屏幕位置（8 档，用现有 custom viewport）、删除宽高比、游戏内旋转改开关、纵向布局入口、内部分辨率改名+扩展档位、纹理转储开关、自定义纹理状态、磁盘着色器缓存归位、手柄页重构（Auto-Map/按键/摇杆/十字/肩键/热键/Combo 多选）、游戏内菜单锁定侧滑/纵向布局/旋转开关、调试日志刷新。
- ✅ 可做（需小 runtime patch）：区域（Config.region 已有）、语言（Config.language 已有）、系统时钟类型（Config.clock 已有）、国家/地区（cfg 需加 country 字段）、生日（cfg 现硬编码 1/1，需加字段）、**线性过滤/纹理采样覆盖**（hardware sampler 加全局覆盖）、禁用右眼渲染（强制 3D 关闭/仅左眼，需 GPU 侧确认）。
- ⚠️ 可做但工作量大 / 需 core：摄像头图像源（core 有 Camera trait，iOS 需实现图片/AVFoundation 帧供给；三路摄像头共画面需 core 扩展）、Amiibo（core `nfc:u` 只有扫描状态、无 tag，完整生效需 amiibo tag 模拟）。
- ❌ 排除：纹理滤镜（Anime4K/Bicubic/ScaleForce/xBRZ/MMPX，GPU 无对应 shader，属大工程）、异步加载自定义纹理、Skip Presenting Duplicate Frames、Limit frames ahead of GPU、CPU 时钟频率（core 固定 CPU 时钟，改动影响 AOT/计时模型）、VSync/GPU timing 模拟/调试渲染器、确定性异步操作、3GX/RPC/主机类型/AirPlay 副屏/立体 3D/LLE/Network/Cardboard VR/Artic Base/大屏占比/屏幕间隔。
- 待补截图：系统时钟类型选项、CPU 时钟频率选项、摄像头「图像来源/摄像头/图像翻转」选项（`setting_layout/` 中尚无）。

### 0.5.0-beta1 进度（2026-12-02）

- [x] **task-28 ios-controls（手柄页/虚拟按键页/映射 store）**：已合并 main `5329e0a`（Gamepad 页、VirtualControlsOptionsPage、ControllerMappingStore、GameControllerInput 新路径；旧路径兼容）。待 ios-ui 接线（3 处）。
- [x] **task-27 gpu（runtime patch 0030 + per-camera FFI + 10x + 纹理转储文档）**：已合并 main `4e59cc2`。
- [x] **task-29 ios-ui（系统/图形/布局页重做 + 三路摄像头 + 游戏内菜单 + 本地化）**：已合并 main `3092fe9`（150+ 新 key，en/zh 齐全）。
- [x] **0.5.0-beta1 shell 构建 + pin**（main `425df1b`）：7,758,623 B / sha256 a9c13dea…，manifest 0.5.0/build1，patches 0001–0030 strict 29/29，xcodebuild BUILD SUCCEEDED，候选检查 46/46 PASS。
- [x] **自检断言对齐 0.5.0 UI**（commit `81ce288`）：perf-selfcheck 528/0、library-selfcheck 121/0；15 项旧断言更新 + 文案/本地化修正。
- [x] **task-30 三平台 0.5.0-beta1 资产 + 发布门预演 PASS**：`out/release/v0.5.0-beta1/`（366,659,489 B，三资产 sha256 已记录），verify 34/0/0，Windows 原生 self-test 47/0/0，macOS 281/281，Linux 41 PASS；Windows shell staging 修复已提交。
- [x] **Edit layout 回归修复**（commit `2338fce` → main `560fb5c`）：游戏内「虚拟按键选项」恢复 Edit layout 行（`menu-edit-controls`），接线 `onEditControls`。
- [x] **CI flaky 修复**（`456ce79` → main `c589e9f`）：aot-cc-cache 自检确定选对象；CI run 46871714016 success。
- [x] **Edit layout 修复后 shell 重建并 pin**（main `ff19af7`）：7,760,217 B / sha256 7c962db8…，manifest 0.5.0/build1，`menu-edit-controls` 已进 bin。
- [x] **beta 资产用新 shell 重建**（launcher 源 ff19af7）：Windows 154,774,814 / macOS 6,418,236 / Linux 205,480,618 B，verify 34/0/0；qa 重装复验 Edit layout。
- [x] **最终 0.5.0 shell 构建并 pin**（main `90f1d34`）：7,760,211 B / sha256 `521cfe64…`，manifest 0.5.0/build1，Info.plist 0.5.0/build1/package 0.5.0，`menu-edit-controls`+`onEditLayout` 在包内。
- [ ] **用户新增（2026-12-02）**：正式 0.5.0 必须包含实体摄像头（真实手机摄像头）、amiibo 读取/加载、New 3DS 模式等全部“评估可实现”功能 → 当前 final 资产作废；gpu task-37 / ios-ui task-38 进行中，待用户提供 amiibo `.bin` dump 与确认附加系统项。
- [x] **实体摄像头/amiibo/New3DS 功能实现并合并**（main `24e99b8`）：gpu patch 0031（amiibo nfc:u + crypto；无 key 时无 tag）、camera live、New3DS FFI；ios-ui AVFoundation 采集/权限、游戏内 Amiibo 页、New3DS 开关。
- [x] **amiitool（MIT）法务归属**：NOTICE + THIRD_PARTY.md 已补补版权/MIT 全文（commit `209aed9` → main `02118b7`），发布包自动携带。
- [x] **最终 0.5.0 shell（实体摄像头/amiibo/New3DS）构建并 pin**（main `cc70a48`，7,856,687 B / `3b003a7b…`，55/55 检查含 NSCameraUsageDescription/新 FFI）。
- [x] **最终 0.5.0 三平台资产 + 完整发布门 PASS**（task-35，源 cc70a48）：366,866,559 B（Win 154,871,789 / `6575df75…`、mac 6,419,267 / `afd7befb…`、Linux 205,575,503 / `22d08a77…`），verify 34/0/0，包内 NOTICE/THIRD_PARTY 字节一致。
- [x] docs 填最终资产 size/SHA + release notes 定稿（`00c7a0d` → main `8577c71`；TBD 0 / 0.4.1 0 / HTML parse OK）。
- [x] docs 公开文案补实体摄像头/Amiibo/New3DS（`6027314` → main `7ce4558`；四语 README/docs EN/ZH/press/media-kit，0 TBD/0 0.4.1/0 旧说法）。
- [x] **RT3+UI3 合并**（main 184c261）：patch 0032 系统资料（用户名/MAC/设备 ID/游戏币/步数）、patch 0033 已解密 amiibo dump、patch 0034 shared-font env；UI 系统页 + Amiibo keys UX。
- [x] AR 日文 ? 根因（iOS 无日文字体）；OFL 日文字体子集已生成 4,290,364 B / 60186f09… → ios-ui task-45 打包+setenv、docs task-46 OFL 法务。
- [x] **日文字体/OFL/UI4 合并**（main `5af61e3`）：App 内嵌 OFL 子集字体 + OFL 文本、App.init setenv、诊断 shared_font；NOTICE/THIRD_PARTY/licenses 已补。
- [x] **含 JP+SC 字体的最终 0.5.0 shell 构建并 pin**（main `2aa5140`）：IPA 14,440,511 B / `0afaefcc…`；内含 JP 字体（60186f09…）+ SC 字体（3,541,376 B / d5c1bbb…）+ OFL 文本；三个 shared-font env + 既有 FFI；77/77 检查 PASS。
- [x] **最终资产（含 JP+SC 字体）**（task-35，源 2aa5140）：`out/release/v0.5.0/` 共 380,049,374 B —— Win 161,456,200 / `fc8e0e17…`、mac 6,421,403 / `593124d8…`、Linux 212,171,771 / `6683f3c5…`；verify 34/0/0；shell 14,440,511 B / `0afaefcc…`。
- [x] **最终资产（用户自备字体支持）**：`out/release/v0.5.0/` 共 380,110,244 B（Win 161,491,059 / `025dff6d…`、mac 6,421,402 / `0f32c146…`、Linux 212,197,783 / `8baab6ef…`），verify 34/0/0；shell 14,466,246 B / `4e04d577…`。
- [ ] qa 用户字体复验（task-60）+ docs 再刷资产数据（task-61）→ **tag v0.5.0 + Release + 上传（需用户批准）**。
- [x] **最终三平台资产 + 发布门 PASS**（task-35，源 2bc2c4c）：374,117,505 B（Win 158,491,504 / `56352e57…`、mac 6,421,264 / `c7b9d356…`、Linux 209,204,737 / `622641b9…`），verify 34/0/0，包内法务含 amiitool + Noto OFL。
- [x] docs 最终资产数值刷新 + release notes 定稿（task-48 `3fe8139` → main `3aa9adc`；12 条：新功能 9 + 修复 3；release notes 已用耐久副本刷新 10,785 B）。
- [ ] docs media-kit.zip 重打包（task-49，进行中）+ qa 最终验收（AR 相机/日文字体/系统资料）→ **tag v0.5.0 + Release + 上传（需用户批准）**。
- [ ] qa 最终冒烟（相机/amiibo 页 UI + New3DS + 回归；实体相机画面/amiibo 读取待用户素材→N/A）→ docs 公开文案补齐实体摄像头/Amiibo/New3DS（task-41，进行中）→ **tag v0.5.0 + Release + 上传（需用户批准）**。

### 0.4.1 发布后清理（2026-12-02）

- [x] 仓库清理：删除可重建构建产物/缓存约 7.5 GiB（`out/launchers` staging、`builder/target`、`tools/devpush/target`、`launcher/windows/src|tests` 的 bin/obj、`out/shell-040`、`out/media-kit-040-work`、旧 0.4.0 构建输出）。
- [x] `/mnt/data/tmp` 清理 28 GiB → 2.1 GiB（保留 3DSFormat wineprefix / wine-mono.msi / 工具副本；删除 AOT 工作区、测试 staging、临时日志、git bundle）。
- [x] 删除 20 个已合并本地分支（仅保留 main；tag v0.1.0–v0.4.1 全部保留）。
- [x] 新增清理维护清单 `.internal/PROJECT-FILES.md`：以后清理项目文件只维护这一份文档。

## 0.3.6 — done（内容已随 0.4.0 发布；以下保留为历史记录）

### 0.3.6 feature candidates（2026-12-01 可行性评估；已随 0.4.0 发布，详见 git 历史）
- [x] **Texture replacement MVP（P0，优先）已完成并随 0.4.0 发布**：runtime/FFI `2cff607`；三平台 launcher 导入/存储/push/UI `3126fa2`；data-dir push fix `48343d9`；0.4.0 真机验证纹理包推送/加载，0.4.1 增加覆盖率诊断（patch 0029 + launcher 工具）。
- [x] **Decrypted CIA 基础游戏（P0/P1）已完成**：iOS shell `GameRom.cia`；builder/pack + 三平台 launcher merged `0cfb664`；用 3DSFormat（Wine+.NET 4.8）把 CCI 转出 decrypted CIA；launcher CLI 本地 AOT 438s、`.32a` 导出/导入；设备 0.3.6 安装后启动 `GameRom.cia`，AOT 110732 entry points/0 fallbacks/0 interpreted，GPU 60fps；加密 CIA 仍拒绝。
- [x] **DLC MVP（P1，数据型）已随 0.4.1 发布**：runtime patch 0028（`zk_set_dlc_paths`/`zk_dlc_status` + preflight）、三平台 launcher 导入/关联/推送/GameInfo/UI、iOS App 发现与 Game Data 页；真机 6/6 contents attach、移除回退、冒充拒绝。
- [x] **Game updates（P2）已随 0.4.1 发布**：三平台 update 导入/关联/推送/UX + AOT-only 硬门（构建失败拒绝、备份/回滚）；macOS 本地 AOT update 构建补齐；真机 update AOT 144,519 entry points/0 fallback。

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
- [x] Avalonia #6/#7 与 sha2 #10/#11 已由升级提交取代（可关闭）；SkiaSharp #8/#9 暂缓（Avalonia pin）；0.3.6 统一处理，不合并进 0.3.5 补丁线。无 .NET 漏洞；RustSec/cargo-audit 未跑。（审计文档已随旧 `.internal` 清理删除。）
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

## 0.4.0 — released（2026-12-01，历史记录）

- [x] **ROM mmap / 流式加载（0.4.0 最终 payload 三游戏 PASS）**：Plan A patch 0021 + 多窗口 patch 0022 merged；最终 shell 7,399,535 B sha256 53025a88…，launcher tar c0254448…。QA task-58：安装/大 ROM hash 修复/jetsam/MHXX 带包 >10min/多窗口/AOT 0 fallback/60fps 全 PASS；Mario/Zelda 冒烟 PASS。纹理命中率仍 0.65%，task-59 修复映射；（评估文档已随旧 `.internal` 清理删除。）
- [x] **启动器版本检查与更新（P1）已随 0.4.1 发布**：三平台 GitHub Releases 检查（semver、Stable/Prerelease、跳过版本）、资产 SHA256/大小/平台校验、staged 更新 + detached helper（等待 PID 退出、备份、回滚）、离线/限流/无 token 降级、UI i18n；验收七状态 + Windows 原生 self-test 47 PASS。

### KBR 复测（2026-12-03 完成：ROM 重解密后启动 PASS；扫描 N/A）

- [x] **KBR 崩溃根因（2026-12-03）**：不是 runtime/FS bug——qa 的 kbr-dec.cia 解密输出 0x77E0000 后 42,088,832 B 全零（RomFS 322 文件受影响，含 Sound/Setting.bin.cmp），游戏读到空配置 → `rom:/` panic。**无需 patch 0038**；qa 正在 Windows VM 重新解密 base+update 并做零尾校验。
- [x] qa 重新解密 KBR base+update（kbr-dec2 4db7dfe4… / upd-dec e756c2cf…，check-cia PASS）→ 重建 GamePack（base 99b8a7cd… / update 8a42f362…）→ **设备启动 PASS**（update v5.3.0、140,834 entries/0 fallbacks、fps60、无 fatal）。
- [ ] KBR 游戏内 amiibo 扫描 N/A（WDA 合成触摸无法稳定进 Collection→amiibo；非产品缺陷，待人工/输入注入改进后补验）。
- [ ] wumiibo identity-only amiibo 已真机加载 PASS；游戏内 scan 待 KBR 修复后复测。
- [ ] Amiibo 页状态只按文件存在显示（runtime 拒绝时仍显示已加载）→ UI 显示 runtime 结果（低优先）。


## 0.5.0 已发布（2026-12-03）

- [x] annotated tag v0.5.0（tag object 6c8391bb…，发布提交 d5f7c92）→ https://github.com/HFYKratos/3ds2apple/releases/tag/v0.5.0
- [x] 三资产已上传并核对 size/sha256：Windows 1f93ac83… 161,490,724 B；macOS bb170d66… 6,421,397 B；Linux b736a2b8… 212,197,540 B（GitHub Latest；Pages 200）
- [x] shell 0.5.0 ae9b269b… 14,466,355 B；patches 0001–0037；发布门 verify 34/0/0、Windows VM 47/0/0、macOS 281/281、Linux 41 PASS
- [x] 本机清理：删除 out/release/v0.4.1、out/release/v0.5.0-beta1、release-notes-0.4.1.md、verification-0.5.0-beta1/；删除已合并本地分支与残留 worktree
- [ ] 0.5.1 候选：KBR 游戏内 amiibo 扫描（输入注入）、Amiibo 页 runtime 状态显示、KBR update 设备复测


## 0.5.1 已发布（2026-12-04）

- [x] annotated tag v0.5.1（tag object 308c9946…，发布提交 a3896ee）→ https://github.com/HFYKratos/3ds2apple/releases/tag/v0.5.1
- [x] 三资产已上传并核对 size/sha256：Windows b25b9dda… 161,470,449 B；macOS 53d5db66… 6,427,836 B；Linux 603680a6… 212,180,073 B（GitHub Latest；Pages 200 且显示 v0.5.1）
- [x] shell 0.5.1 d693caf8… 14,444,171 B（Info.plist 0.5.1/1/0.5.1）；patches 0001–0039；发布门 34/0/0、Win VM 47/0/0、mac 281/281、Linux 41 PASS；VM 皮肤单测 26+94
- [x] docs：四语 README/docs/press + media-kit 0.5.1、release notes 0.5.1（资产数字已填、TBD=0）；CI/Pages success
- [x] 本机清理：旧 out/release/v0.5.0、v0.5.1-beta1…beta7、release-notes-0.5.0.md 删除（0.5.0 备份 /mnt/data/tmp/050-release-old/）
- [ ] 0.5.2 候选：皮肤长尾（Manic animation/selfRetracting/音效、debug hitbox、screens filters、iPad splitView、非皮肤 stage 统一、自由缩放/翻转）、KBR 游戏内 amiibo 扫描输入注入、Amiibo 页 runtime 状态显示等
