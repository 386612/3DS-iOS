# TODO

> 当前已发布：**0.5.5**（2026-12-05，tag v0.5.5 / GitHub Latest）。下一版本：**0.6**（0.5.6 发布工程已并入；规划见 .internal/0.6-plan.md）。

## 0.5.5 已发布（归档）

- [x] LLVM/LLD 23.1.7 + 3dsrecomp d143f2c；AOT A/B 通过
- [x] 全量 14 GamePack 重建（20 ROM 文件覆盖，4 update-aware，DLC 不建 AOT）
- [x] Avalonia 12.2.1；SkiaSharp 3.119.4（4.x 推迟 0.6）
- [x] 40 patches → 9 个逻辑 groups；T0==T1；GROUPS.md
- [x] 0.5.5 shell 7,904,862 / 242ef2b3…；5-game QA PASS；三资产 367,220,039 B
- [x] tag v0.5.5 + GitHub Release + 三资产；Pages/media-kit 0.5.5
- [x] 0.5.4 旧资产/证据/tmp/worktree 清理；agent 手册更新
- [x] 发布后 CI fixture（LLVM 23.1.7）修正

## 0.6（0.5.6 发布工程已并入）

- [x] 当前文案 LLVM 23.1.6→23.1.7（iOS About/Localizable、NOTICE、builder/launcher README/tools）
- [ ] 0.6 shell 重建 + 三资产；About/NOTICE/THIRD_PARTY 一致
- [ ] 发布 preflight：旧 LLVM 版本/许可文本检查；tag CI 绿色
- [ ] pymobiledevice3 11.65→11.69；WDA profile 2026-12-11 前重签
- [ ] docs/README/Pages/media-kit 0.6；agent 手册清理旧路径
- [ ] 0.6 发布门（tag/Release 需用户批准）

## 功能候选（0.6 只选一个主功能）

- [ ] **A. 本地多人（GitHub #12）**：maintainer 已承诺 0.6.0 研究；先做 UDS/本地无线协议与双设备可行性 spike + 最小握手原型，不承诺完整联机
- [ ] **B. DLC/update 随包**：可选把 decrypted update.cia / dlc/*.cia 随 .32a 和/或 self-contained IPA 携带，导入/部署时推送；需 manifest v2/兼容设计；DLC 仍 data-only，不能编译进 GamePack
- [ ] **C. SkiaSharp 4.x**：等 Avalonia 支持 SkiaSharp 4 native 后评估

## 0.7 / 后续

- [ ] 未选中的主功能（本地多人或 DLC/update 随包）转 0.7
- [ ] 10x 分辨率保持关闭；CPU JIT/解释器不做
