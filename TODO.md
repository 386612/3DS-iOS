# TODO

> 当前已发布：**0.5.4**（2026-12-05，tag v0.5.4 / GitHub Latest）。下一版本：**0.5.5**（工具链/依赖维护为主）。

## 0.5.4 已发布（归档）

- [x] KBR AddressArbiter stale waiter 修复（patch 0041）；diag 2×8min + product 8min PASS（59–60fps）
- [x] 内部分辨率 8x hard cap；9x/10x 隐藏；旧设置迁移 8x
- [x] O1/O2/O3/Oz 12 格：12/12 首载，58–60fps；O2 默认不变
- [x] MHXX O2/Oz 冷启 8/8+8/8；矩阵 FE/Ocarina/MH3G PASS
- [x] tag v0.5.4 + GitHub Release + 三资产（367,140,632 B）；verify 34/0/0；Win native 47；macOS 281/281
- [x] Pages/README/release notes/media 更新；旧资产/证据/tmp/worktree 清理；agent 手册体系建立

## 0.5.5 / 待办

- [x] 工具链 A/B：LLVM 23.1.7 + 3dsrecomp d143f2c（main 9369ee2，代表 pack/AOT 通过）
- [ ] 全量 14 GamePack 重建（task-234，进行中）
- [x] patch 40→9 groups（T0==T1；GROUPS.md；main f33afa8）
- [ ] Avalonia 12.2.0→12.2.1（launcher，低风险）+ 自测
- [ ] SkiaSharp 3.119.4→4.159.0 评估完成：Avalonia pin 3.119.4 native，0.5.5 不升级，推迟 0.6
- [x] Avalonia 12.2.1 已合并 main 78f66a6（SkiaSharp 保持 3.119.4）
- [ ] pymobiledevice3 11.65→11.69（测试工具）；WDA runner profile 2026-12-11 前重签
- [ ] media-kit/press 如仍含 0.5.3 卡片，更新或移除
- [ ] KBR 偶发孤立 present spike 观察（非阻塞）
- [ ] 0.5.5 发布门（tag/Release 需用户批准）；规划见 .internal/0.5.5-plan.md
