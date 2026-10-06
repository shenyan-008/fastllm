# 随机分段验收 第三轮（random-seg-r3，2026-10-01 23:31–23:4x）：**按用户批准停止，作废**（证据全留）

## 停因（脚本 bug 第二次，同族）
`drain()` 用了计数恒等式 `enqueued == committed + write_skipped`，但**准入阶段被拒的检查点没有 enqueue 行**
（实测 enqueued=93 / commit-submitted=85 / write_skipped=44，差 −36）⇒ 每次等满 900 秒。
另发现"等在途归零"同样不可满足：`store_inflight` 长期停在 190–383 MB、queued=0、其后 535 行日志无新 durable。
最终改为**只认"日志与水位连续静默"**（见脚本 docstring 的三条教训）。

## 本轮撞出的产品级事实（重要，需继续查证）
在长上下文累积到约 149K 时出现大批跳过，原因实测分类：
- `host_budget_no_victim`（host_limit=8 GiB）**×31**
- `gpu_pin_budget device=0 required≈266–279 MB > gpu_limit=256 MiB` **×4**
- `v4_record_payload_bounds`（16 MiB 记录上限）**×5**
- `ssd_d2_submit` ×3、`dedup_joined` ×1
命中侧：`[PrefixCache] restored: tokens=N source=memory target_state=complete`（本轮为内存命中；SSD 恢复待重启验证）。
⇒ **"极端过载保最新"在 256K 随机累积流量下真实发生**，正是此前三轮压测没撞出的 `host_budget_no_victim` 路径。

## 待查证（未完成）
`store_inflight` 为何在 queued=0 时长期保持 190–383 MB 且其后无 durable：
疑似 host_budget 拒绝后**预留额度未释放**，导致预算长期满 ⇒ 之后所有检查点持续 `host_budget_no_victim`。
**尚未读代码核实**，列为待查项，不得当作结论。

## 保留产物（未删除）
`build-rewrite/ssd-throughput-v4/random-seg-20261001c/random-seg-r3/`：a-01..16、c-01..03、b-01..07、
manifest.json、server.log、cache/、hit-monitor.jsonl、hit-monitor_live.jsonl、
`evidence/machine-accept-20261001/random-seg-run3.log`、`random-seg-hit-monitor-live.log`
