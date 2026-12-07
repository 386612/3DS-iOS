# TODO

> 当前已发布：**0.6.0**（2026-12-07，tag v0.6.0 / GitHub Latest）。下一版本方向：**0.7**（本地多人研究/实验延续；见 .internal/0.6-plan.md 与本地多人报告）。

## 0.6.0 已发布（2026-12-07 归档）

- [x] tag v0.6.0（annotated a11c6698…，发布提交 6f4bec5）+ GitHub Release Latest + 三资产
- [x] 三资产：Windows 21d0f94b… 155,172,399 B；macOS 4dbcf11e… 6,654,445 B；Linux a64a7821… 205,907,537 B；shell 23478eda… 8,047,530 B（0.6.0/1/0.6.0）
- [x] 发布门：verify-release 34/0、Windows native 47 PASS、macOS 287/287、Linux OK、P1-e PASS（含 documented limitations）
- [x] P2 T2：双 WDA + 热点网络下房间/100×1KiB 双向 echo/前后台/断线 PASS（家庭 Wi-Fi 失败为 AP 隔离，非代码）
- [x] docs/README 四语/Pages/press/sitemap/media-kit 0.6.0（12-07 上线）；CI Host self-checks 修复后 main 绿（85378ad）
- [x] 发布后门：iOS 0.5.5→0.6 更新提示/通知 PASS；Linux/Windows/macOS 真实 0.5.5→0.6 自更新 PASS（证据 verification-0.6/post-release/）

## 0.5.5 已发布（归档）

- [x] LLVM/LLD 23.1.7 + 3dsrecomp d143f2c；AOT A/B 通过
- [x] 全量 14 GamePack 重建（20 ROM 文件覆盖，4 update-aware，DLC 不建 AOT）
- [x] Avalonia 12.2.1；SkiaSharp 3.119.4（4.x 推迟 0.6）
- [x] 40 patches → 9 个逻辑 groups；T0==T1；GROUPS.md
- [x] 0.5.5 shell 7,904,862 / 242ef2b3…；5-game QA PASS；三资产 367,220,039 B
- [x] tag v0.5.5 + GitHub Release + 三资产；Pages/media-kit 0.5.5
- [x] 0.5.4 旧资产/证据/tmp/worktree 清理；agent 手册更新
- [x] 发布后 CI fixture（LLVM 23.1.7）修正

## 0.6 P0 发布工程（已完成）

- [x] 当前文案 LLVM 23.1.6→23.1.7（iOS About/Localizable、NOTICE、builder/launcher README/tools）
- [x] 0.6 shell 重建 + 三资产；About/NOTICE/THIRD_PARTY 一致
- [x] 发布 preflight：旧 LLVM 版本/许可文本检查；tag CI 绿色
- [x] pymobiledevice3 11.65→11.69；WDA profile 2026-12-11 前重签
- [x] docs/README/Pages/media-kit 0.6；agent 手册清理旧路径
- [x] 0.6 发布门（tag/Release 需用户批准）

## 0.6 P1 主功能：DLC/update 随包（已完成）

- [x] 设计稿：.32a v2 / single-game IPA 嵌入格式、manifest/GameInfo、哈希、旧 v1 兼容、大小/失败路径
- [x] .32a v2：可选 update.cia + dlc/*.cia；导入/导出/部署推送；加密/损坏拒绝
- [x] single-game IPA：嵌入 update/DLC 数据；app 启动发现/加载；无 launcher push
- [x] 设备验收：Game data 页面、实际 update/DLC 游戏、体积/内存
- [x] 错误路径：加密 update/DLC、DLC 与 base 不匹配、旧包兼容

## 0.6 P2 本地多人早期测试（研究/实验完成，完整实现留 0.7）

- [x] 参考 Azahar/Citra 公开文档/架构（只读；不复制 GPL 代码/文本）：UDS/local wireless、HLE 服务边界、LAN/双设备拓扑
- [x] 可行性报告 + 最小双客户端/双设备测试方案；iOS 本地网络权限/多播限制
- [x] 若可行，最小握手原型（不承诺 0.6 完整联机）

## 0.6 P3

- [ ] SkiaSharp 4：等 Avalonia 支持 SkiaSharp 4 native 后评估
- [ ] 完整 local multiplayer 实现留 0.7（0.6 已完成可行性研究 + diag 原型 + T1/T2 设备验证）