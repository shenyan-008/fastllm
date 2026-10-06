# 当前验收清单

（2026-10-01 第二轮更新：把已完成但仍未打勾的 7 项补勾并附证据；新增本轮两处修复的验证项；记录用户裁定。）

## 一、实现、构建与故障验证

- [x] 改前源码、库、交接和经验备份。（`closeout-p3-20260930/fix-backup*/`、`fix-livebytes-merge-20261001/backup/`）
- [x] SM75最终构建、Built target、make_exit=0、无error:。
- [x] closeout定向回归。
- [x] disk_prefix_store_test。
- [x] disk_prefix_hostlimit_test。
- [x] disk_prefix_format_test重编并通过。（`fix-livebytes-merge-20261001/ctest-final.log`：Passed）
- [x] storage/coordinator目标重编并通过。（同上：Passed）
- [x] 当前最终补丁ctest -R disk_prefix复核。（**5/6**，唯一失败为基线既有 `packedReadReuse`，base a9020bef 同一断言）
- [x] 当前库真实短写/系统调用重放。（短写 96/96、系统调用 74/74；**对象是 `disk_prefix_store_test.dir` 的 .o，不是产品 .so**）
- [x] descriptor-before-COMMIT独立审计覆盖。（`ssd_audit_cache_v4.py` 反证 + 5 个缓存重审 OK）
- [x] P3模型准入、后台排空、budget、shutdown验证。（静态核查 `A-drain-report.md`/`B-budget-lock-report.md` + 真机 shutdown/kill9；模型层准入本身未做真机专项）
- [x] 当前库interval2048/4096真实持久化吞吐。（`closeout-p3-20260930/THROUGHPUT_ANALYSIS.md`）
- [x] 并发落盘 C=1/2/4/8。（同上 §3.6）
- [x] 盘持续写带宽上限。（同上 §3.3–3.5）
- [x] 正常停/强杀后重启。（`STOP_KILL_REPORT.md`）
- [x] 真实淘汰/真实压缩。（`ERASE_COMPACT_REPORT.md`）

## 二、本轮修复（2026-10-01 第二轮，库 `c6650e8a…`）

- [x] 重建/压缩后 `roots.bytes` 写真实占用（`LiveBytes()` 不再为 0），配额/FIFO 淘汰判据恢复可用。
- [x] 同根单 actor：`DiskPrefixV4Store::OpenShared()` 进程内复用（配额不一致 fail closed）。
- [x] CPU 用例 3 个（`liveBytesSurvivesRebuildAndCompact`、`sameRootSharesOneStore`、`cacheNamespacesShareOneStore`）。
- [x] 变异反证：撤掉两处修复后新用例 7 条断言失败（`red-tests.log`）。
- [ ] 真机重跑确认"已用空间"与配额在真机上仍正确。（等 407ms + 写侧并行校验改完后只跑一次）

## 三、门禁与交付

- [x] **149 MB/s 门槛：用户裁定跳过**（该口径在本负载下由产生节拍封顶 108.6 MB/s，非落盘限制；报告需并列忙时 360 MB/s、真实时间 100 MB/s 及原因）。
- [ ] 当前库与2486388a相邻交错A/B。（**用户裁定放到最后**；需按提交 `5e81c371` 重编参照库，重编指纹未必等于 2486388a）
- [ ] P4冻结manifest。
- [ ] P5七行矩阵。（**多模态首/中/尾用户裁定以后跑**）
- [ ] P6文档、经验和资源清零。
- [ ] 250K（全部前置通过且另获批准后）。

## 四、用户已裁定不做 / 暂不做

- v3 旧缓存：不管（不挂载）。
- shutdown drain（修1）：不做。
- 34 GiB 测试残留：保留不删。
- 同根双实例：已由本轮 `OpenShared` 修复（不再是"先不动"）。

已知基线失败：disk_prefix_cache_test `packedReadReuse`，base a9020bef同一断言。
