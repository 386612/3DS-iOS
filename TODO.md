# TODO — 3ds2apple

> 2026-12-04 · 0.5.1 已发布；本文件只保留当前状态与下一轮候选，历史见 GitHub Releases/tags。

## 当前已发布

- v0.5.1（2026-12-04，GitHub Latest）：tag v0.5.1（tag object 308c9946…，提交 a3896ee）
  - Windows b25b9dda… 161,470,449 B；macOS 53d5db66… 6,427,836 B；Linux 603680a6… 212,180,073 B（合计 380,078,358 B）
  - shell d693caf8… 14,444,171 B（patches 0001–0039，Info.plist 0.5.1/1/0.5.1）
  - 发布门 34/0/0（Win VM 47/0/0、macOS 281/281、Linux 41 PASS）；VM 皮肤单测 26+94
  - 文档/站点四语 + press/media-kit 均 0.5.1；Pages success

## 2026-12-04 维护完成

- [x] ROM 全量整理：15 文件 / 13G，全部解密、扁平到 ROM/base|update|dlc，按 SMDH 命名；删除旧 encrypted/decrypted、zip、加密源
- [x] 纹理整理：texture/MonsterHunterXX/Asuna/（12.9GB，35,986 files / 35,544 PNG），RAR 已删除
- [x] 项目清理：out/launchers staging、各 launcher bin/obj、devpush/builder target、旧 beta 证据、/mnt/data/tmp 旧构建（71G→3.2M）已清理；发布物 sha 校验未变
- [x] 文档：AGENTS/PROJECT_HANDOFF/PROJECT_FILES 重写为当前状态；删除过期 0.5.0 计划；cheats/ 加入 gitignore
- [x] 字体目录整理：font/console/shared_font.bin（3,145,728 B，0a3c76ee…）+ 使用前阅读.txt；原 zip 已删
- [x] GitHub：v0.5.1 之后提交身份统一为 HFYKratos；CI 非目标记录移到 CONTRIBUTING 且 selfcheck 改为检查它（不再被文档重写打断）；issue #12 已礼貌回复计划 0.6.0 评估
- [x] 金手指归档：cheats/0004000000197100 - MONSTER HUNTER XX/0004000000197100.txt（无 README/variants；.gitignore）

## 0.5.2 候选（待排期）

- 皮肤长尾：Manic animation 播放/selfRetracting/音效、debug hitbox、screens filters、iPad splitView、非皮肤 stage 统一、自由缩放/翻转
- 相机/输入：KBR 游戏内 amiibo 扫描（WDA 输入注入限制）、Amiibo 页 runtime 状态显示
- 兼容性/性能矩阵、zk_perf 计数拆分、iOS GamePack hints 重建
- 金手指：启动器「导入金手指」已实现（task-130，未发布）：右键 Import cheats… → 校验 <TITLEID>.txt（Citra/Azahar 格式/大小限制）→ 推送 Documents/Cheats/；归档结构 cheats/<TITLEID> - <英文名>/<TITLEID>.txt 已应用（无 README/variants）

## 规则提醒

- 任何 tag/Release/上传/替换资产必须先得到用户明确同意。
- 公开文本不出现商业游戏名；ROM/纹理/用户数据不入 git。
- 清理前先读 .internal/PROJECT-FILES.md 的永不删除清单。

## 已排除 / 不实现（reference emulator 对照记录）

- 不内置 Cheat code manager：金手指仅用户自备 txt（启动器导入 + App 读取），不下载/不内置代码库。
- 不实现 Network/本地联机、LLE、CPU JIT、CPU 频率、3D 立体、AirPlay 副屏、纹理滤镜（Anime4K/xBRZ 等）、Artic Base、3GX/RPC、唯一数据主机类型等（reference emulator 的对应项不纳入本产品）。

## 0.5.2（开发中，未发布）

- [x] 启动器导入金手指（task-130，已合并）：右键 Import cheats…/Remove cheats；校验 <TITLEID>.txt（Citra/Azahar、≤256 KiB/≤128 条/≤1024 行）；Deploy 写入 Documents/Cheats/；macOS 入口待 VM 编译验证
- [x] 字体回退（task-131，已合并）：删除内置 Noto JP/SC 与语言自动选择；只用默认字符集，用户自行导入 shared_font.bin
- [x] 字体文档/许可残留清理（task-136，docs，已合并）：NOTICE/THIRD_PARTY/licenses/docs/media-kit；App 本地化过期键交 ios-ui task-137
- [x] 游戏内菜单黑块删除（task-132，已合并）：去掉菜单上滑时背景 dim 层，保留点按外部关闭

## 0.5.2 已发布（2026-12-04）

- [x] 最终 shell 8ff8f323…（7,888,376 B，Info 0.5.2/1/0.5.2）；三资产 Win 154,927,115 / mac 6,574,741 / Linux 205,628,446；verify 34/0/0
- [x] 文档/站点/媒体包 0.5.2 已填最终数字；release notes release-notes-0.5.2.md；Pages 部署中
- [x] 最终 UI-final shell 012958e2…（7,901,111 B）/ 三资产 154,944,643 / 6,574,756 / 205,644,367；verify 34/0/0；qa final2 无 FAIL；Pages/CI success
- [x] tag v0.5.2 + GitHub Release + 三资产已上传（Latest）；本机 v0.5.1/旧证据已清；Pages/CI success

- [in_progress] qa task-133：兼容性矩阵 5/11（4 PASS 短测 + KBR FAIL long-run）；其余 6 款待续建 GamePack
- [x] qa task-142（完成）：第二款 title-A 稳定 61fps → KBR 特有；相机/锁屏/HUD/GPU/audio/内存/AOT 排除
- [x] gpu task-141（结论）：KBR 特有长时退化，根因候选 guest thread table/HLE/cache/局部热；0.5.2 记为已知/未修复，转 0.5.3
- [x] gpu task-134（已合并）：崩溃/兼容性 triage 管线（scripts/triage/crash-triage.py、字段表、隐私规则）
- [x] ios-controls task-135（已合并）：皮肤 animation/sound/filters/debug hitbox/iPad splitView/统一窗口 stage；VM 预检中（task-138）
- [ ] qa：WDA 输入自动化补强（把相机/金手指/Amiibo 页等人工项变成可回归）
- [x] gpu task-138：VM 预检全绿（xcodebuild 0 error；Settings 63/Skin 100/Artwork 26）
- [in_progress] gpu task-140：0.5.2-beta1 shell 已构建并 pin（7,924,789 B / 0312e2c4…）；launcher task-143 正在构建 beta1 三平台资产
- [x] ios-controls task-139（已合并）：删除皮肤 Behaviour 区，默认启用美术/音效
- [x] ios-ui task-144（已合并）：皮肤 artwork 过期提示/注释改为“先打开切换控制再编辑默认按钮”
- [ ] 0.5.2 beta 构建/QA 验收（等预检 + qa 矩阵结果）



## 0.5.3 候选

- **KBR 长时性能退化（已知/未修复）**：guest cycles/frame 恒 4.48M，host run 5.7→33ms；已排除相机/锁屏/PerfRestricted/GPU/audio/IO/内存/AOT/通用热；候选 guest thread table/调度 O(n)、HLE/cache、局部热。诊断 patch 在 gpu-kbr-diag fb0831c，待 launcher 可部署路径后加 host CPU/thread/HLE + App thermalState，再修 scheduler/cache 或 thermal-aware 30fps。

- **内部分辨率即时生效（方案 A）**：运行中动态重建 render target/pipeline（保留 emulation 状态），实现设置后无需重启游戏；先由 gpu 做 1 天可行性/风险评估（Vulkan/MoltenVK 纹理/framebuffer/pipeline/深度缓冲重建与首帧卡顿），确认工作量后再排期。0.5.2 保持「需重启游戏生效」。


## 0.5.3（规划中，详见 .internal/0.5.3-plan.md）

- [ ] P0 KBR 长时性能根因/修复（gpu+qa；pack 已修 140,834/0%，但 KBR 首启数据分享弹窗无法自动 dismiss，等用户手动或输入注入）
- [x] P0 内部分辨率 A-reduced 原型已合并 main（patch 0040 + zk_apply_render_scale + pause 应用）；待 0.5.3 最终构建批次跑 Xcode/GPU/内存/回退验证
- [ ] P0 兼容性矩阵收尾：已测 9/11 base；新 ROM 3 base + MH4G update + FE DLC PASS；FE/Ocarina/MH3G gameplay 与 KBR 受输入阻塞；MHXX O2 首次加载 flaky（Oz 8/8 vs O2 3/8）
- [ ] P1 WDA 自动化补强（KBR 弹窗/长时 gameplay 输入仍阻塞）、Amiibo 游戏内扫描验证
- [ ] 0.5.3 最终构建批次（验证 A-reduced + 新 UI/pack failure 文案）与发布门；tag/Release 需用户批准

## 0.5.4（规划中，详见 .internal/0.5.4-plan.md）

- [ ] 复查 MH4G update AOT：运行中 interpreted 0.10–0.11%（非 0.00%），确认是否符合 AOT-only 0 fallback 口径；0.5.3 记录为 0.10–0.11% 不写 0.00%

- [ ] 真机实测 O1/O2/O3/Oz（≥3 款游戏）选最佳默认构建选项；记录 GamePack 大小/构建耗时/5min fps/CPU/温度
- [ ] 若改默认值，同步 launcher/README/release notes/缓存标记

