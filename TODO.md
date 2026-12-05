# TODO

> 当前已发布：**0.5.3**（2026-12-04，tag v0.5.3 / GitHub Latest）。下一版本：**0.5.4**。

## 0.5.3 已发布（归档）

- [x] tag v0.5.3（tag object `bbc40567…`，发布提交 `381937e`）、GitHub Release、三资产上传（367,200,266 B）
- [x] verify-release 34/0/0；Windows 原生 47/0/0；macOS 281/281；Linux self-test OK
- [x] A-reduced 真机 strict resume PASS；CI/Pages success
- [x] 旧 0.5.2 资产/证据、/mnt/data/tmp 清理；文档/handoff 收口

## 0.5.4（规划中，详见 .internal/0.5.4-plan.md）

- [ ] 真机实测 O1/O2/O3/Oz（≥3 款游戏）选最佳默认构建选项；记录 GamePack 大小/构建耗时/5min fps/CPU/温度
- [ ] 若改默认值，同步 launcher/README/release notes/缓存标记
- [x] **KBR 长时根因与修复**：AddressArbiter stale waiter（patch 0041，main 37c5e92）；diag 2×8min + product 8min PASS（59–61fps）
- [ ] MHXX O2/Oz 首次加载成功率后续验证（已有 O2 3/8、Oz 8/8）
- [ ] A-reduced 10x 内存峰值采样
- [ ] 矩阵剩余：FE/Ocarina/MH3G gameplay（element click 输入）、矩阵补齐
- [ ] 复查 MH4G update AOT interpreted 0.10–0.11% 是否符合 AOT-only 0 fallback 口径
- [ ] 0.5.4 发布门（tag/Release 需用户批准）
