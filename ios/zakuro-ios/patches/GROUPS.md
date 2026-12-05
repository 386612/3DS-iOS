# Zakuro patch groups

> 维护者：gpu；最后更新：2026-12-05。
> 合并前 Zakuro base：14e5786904727f8438600741e6b74b65be5e9f42（40 个原 patch）。
> 合并后：9 个 group patch；原始 40 patch 全部覆盖；T0/T1 见 verification-0.5.5/patch-consolidation/tree-hash.txt。

## 规则

1. group patch 必须按编号顺序 apply；不得重排、拆分或跳过。
2. 新建/修改 patch 前先查本文件：与现有 group 文件/函数重合或相关，直接改原 group patch；只有完全无关才新增 group。
3. 任何 group 内容变更都要重跑：clean 14e5786 strict apply、tree hash、iOS app/shell 构建、KBR 8min + MHXX O2/Oz + FE/Ocarina/MH3G 矩阵 smoke。
4. 合并前后 tree hash 必须一致；不一致必须逐 hunk 解释，否则回退。
5. 已发布 tag/资产/shell 不改；本目录变更走新版本。

## Groups（apply 顺序）

| # | patch | 原始 patch | 文件/函数区域 | owner |
|---|---|---|---|---|
| 1 | 0001-vulkan-presenter.patch | 0001,0002,0008-0010 | MoltenVK instance、pipeline cache、presenter layout/viewport/rotation、gpu lib | gpu |
| 2 | 0002-gpu-diagnostics-vertex.patch | 0003-0007,0013-0020 | Rasterizer 的 profiling/sort/draw class/fragment build、vertex fetch/probe/attribute/stall、texture copy/readback | gpu |
| 3 | 0003-rom-streaming.patch | 0021-0022 | services/fs prefix read、zakuro-fs prefix stream/window cache | gpu |
| 4 | 0004-texture-pack.patch | 0023-0026,0029 | gpu pack 的 memory/hash、HD streaming、HD A4 skip、coverage、flip | gpu |
| 5 | 0005-linear-memory-dlc.patch | 0027-0028 | svc/loader linear heap region、DLC title probe/diagnostics | gpu |
| 6 | 0006-settings-compliance.patch | 0011,0030,0032 | enhancements LIST 移除（合规）、camera/cfg/console settings、system profile | gpu |
| 7 | 0007-amiibo-nfc.patch | 0031,0033,0037,0038 | amiibo/nfc live tag、decrypted dump、identity-only、decrypted-only | gpu |
| 8 | 0008-shared-font-home.patch | 0034-0036,0039 | shared font path/CJK/user block、home symbol glyph | gpu |
| 9 | 0009-runtime-kbr.patch | 0040-0041 | render scale reload；Kernel::end_wait AddressArbiter waiter 清理（KBR fix） | gpu |

## 原始 40 patch 到 group 的完整映射

0001,0002,0008-0010 -> 0001
0003-0007,0013-0020 -> 0002
0021-0022 -> 0003
0023-0026,0029 -> 0004
0027-0028 -> 0005
0011,0030,0032 -> 0006
0031,0033,0037,0038 -> 0007
0034-0036,0039 -> 0008
0040-0041 -> 0009

## 验收记录

- clean 14e5786 + 原 40 patch：T0=d2f8df161ddbb30b774e3a0943857b0d81ae59d8。
- clean 14e5786 + 9 group patch（严格顺序）：T1=d2f8df161ddbb30b774e3a0943857b0d81ae59d8。
- 40/40 覆盖，T0==T1；strict apply 通过；详见 verification-0.5.5/patch-consolidation/。
