# 关键数字 → 证据出处索引（2026-10-02，只读汇编）

> 用途：任何"引用某个数字"的结论都必须能在这里找到**文件:行**；找不到的标"未找到"，不得猜。

| 数字 / 结论 | 值 | 出处（文件:行） | 备注 |
|---|---|---|---|
| r9 进程内最长命中 | 253,952 / 256,026（99.19%） | `evidence/machine-accept-20261001/random-seg-run9.log`（lane B B13 行） | 上限 256,000（interval=256 ⇒ 99.99%） |
| **r9 重启恢复命中** | **143,360 / 256,026（56%）** | `build-rewrite/ssd-throughput-v4/random-seg-20261002f/random-seg-r9/server-restart.log:131` → `restore: cached=143360 need_recompute=112666 all=256026` | **r9 轮次**；此前文档代理未找到，已定位（含 `read_bytes`/`ms` 同文件） |
| r8 重启恢复命中 | 47,104 / 256,026 | `evidence/machine-accept-20261001/R8-RESULT.md:13` | 对照基线 |
| r9 丢点计数 | 9（`queue_limit` 3 + `ssd_d2_submit` 6） | `build-rewrite/ssd-throughput-v4/random-seg-20261002f/random-seg-r9/server.log`（`grep -c write_skipped`=9；reason 直方图） | 判据①未达成 |
| r9 第一次跑的丢点实证 | 13× `cancelled_then_still_full` + 1× `admission_capacity_unavailable` | `build-rewrite/ssd-throughput-v4/random-seg-20261002e/random-seg-r9/server.log`（2133 行） | 准入 4 槽门槛的首个实证 |
| 每检查点落盘字节 | 约 190 MB（实测 188.1–194.7） | `SHAPE-PROBE-NOTE.md`；`r9/server.log` 的 `v4-durable objects_bytes=`；`evidence/stress-overload-20261001/run-*.log` | 代码注释 `qwen3_5_persistent.inc:68` 写的 0.9 MB 错约 200 倍 |
| 存储满负荷吞吐（复核开 / 关） | 240–265 / 280–308 MB/s | `evidence/machine-accept-20261001/shape-probe-strict.log`、`shape-probe-loose.log`（含 `.regenerated.log`） | 第二轮归档；第一轮原始日志被误删（数值见 NOTE） |
| 单检查点 p50（复核开 / 关） | 354.3 / 244.6 ms | 同上 | 稳态预算 700 ms（368 token/s、interval 256） |
| store 单写者历史上限 | 203.3 MB/s | `evidence/closeout-p3-20260930/THROUGHPUT_ANALYSIS.md:59` | 与本次实测 240–265 对比可见 actor 去白干的收益 |
| 裸盘顺序写 / 单线程 SHA256 | 1.1–2.5 GB/s / 444 MB/s | 同上 `:71-74`、`:89` | 证明瓶颈不在盘 |
| 审计（r9） | `清单对象长度不符`×20（工具未适配） → 工具已修 | `build-rewrite/audit-r9-real.log`；修复见提交 `44352e25` | 修后对真实 Route B 目录 `OK`、坏块三注入全 FAIL |
| CPU 验收（当前 HEAD） | 10/10 PASS | `build-rewrite/build-w1c.log`、`run-w2-*.log` | `disk_prefix_cache_test:292 packedReadReuse` 为既有基线失败 |
| SQLite 竞争诊断契约 | `contested_commit=0 error=...code=5` / `retry_commit=1` | `build-rewrite/run-w2-*.log` 的 `[sqlite-diag]` 行 | 用户批准的 ⑨ 项 |
| 探针第一轮日志被误删 | 数值仅存 | `SHAPE-PROBE-NOTE.md`；`EXPERIENCE.md`（ERR 行） | 原始文件不可恢复，如实标注 |
| packed-log-2 归属 | 分支 `feat/ssd-prefix-cache`，提交 `f403a32c` | `git show f403a32c --stat`（只读）；本基线 0 命中 | 见文档标注 §5.1/§12.5 |
| `ssd-prebaseline-20260927` | `2caf0a9762c422e73a18d3f635f858ce389e41e6` | `git rev-parse ssd-prebaseline-20260927`（只读） | 计划所写 `7f222376` 未找到 |
