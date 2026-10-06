# B 方案（窗口化 pin→拷贝→释放）验收清单 — 2026-10-02

> 依据：用户口径⑮"默认优先业界成熟做法"；B = vLLM 按块 pin/拷/拔、SGLang 拷贝完成即释放 staging 的同构做法。
> 目的：B 一交付就按本清单**一次**验完，不临时决定验什么。

## 一、静态不变量（只读 grep 即可核对，编译前先查）
| # | 不变量 | 核对方式 | 当前基线（改动前） |
|---|---|---|---|
| S1 | **全仓只有一处 `Pick()`** | `grep -n "Pick(" src/models/qwen3_5_persistent.inc` | 仅 `:1476` |
| S2 | 每个窗口的页在**该窗口拷贝完成后即归还**（不等到整段结束） | 读 `D2CopyIntoSlot` 的归还循环 + 新增窗口循环 | 归还点 `:2086-2090`（拷一页拔一页） |
| S3 | 窗口字节 **≤ `gpuBudget[rank]/2`**（保证窗口本身恒能通过预算） | grep 窗口夹取逻辑 | 新增 |
| S4 | `state->issued = length` **只在全部窗口成功后**执行 | 读前移点位置（必须在窗口循环之外/之后） | 前移点 `:1498` |
| S5 | 失败路径**释放本窗口已 Pick 的页**且不泄漏（`pinnedGpuBytes` 回零） | 读错误分支 + 计数 | 新增 |
| S6 | **未改**磁盘格式/magic/记录类型/可见性协议；**未加 store 写者** | `git diff` 检查 `.h/.cpp` 中格式常量与 writer 路径 | 不应出现 |
| S7 | 快照 kv **逐字节不变**（bundle 顺序、begin/tokens/ranges/bytes/offset） | 各窗口拼接后与窗口化前同一构造；用既有 `routeb_probe` 比对 | 探针 `kv_byte_identical=1` |
| S8 | 计数只**追加**（`pin_windows_total` / `pin_window_max_bytes` / `pin_peak_bytes`），未改名删字段 | `git diff` 检查 Profile/打印 | 不应出现改名 |

## 二、CPU 验收（GPU 空闲时执行，一次编译）
```
cd build-rewrite && TMPDIR="$(pwd)/tmp-scratch" make -j36 \
  fastllm_tools disk_prefix_store_test disk_prefix_coordinator_contract_test \
  disk_prefix_hostlimit_test disk_prefix_format_test disk_prefix_storage_test
```
判据：`grep -c 'error:'` = 0；逐个运行 exit=0（store 全量 + P0GUARDS/B7/CANCEL/SHARED/A3、contract、hostlimit、format、storage）；
`routeb_probe` 重建后跑出 **PROBE PASS failures=0** 且 `kv_byte_identical=1`（验证 S7）；
审计脚本对探针产物目录 **rc=0**（验证 ⑥ 未被破坏）。
> 说明：pin 是 GPU 侧行为，**CPU 侧无法验证窗口化本身**，只能验证"没破坏已有语义"。

## 三、真机判据（唯一一次跑，由看门狗守护）
| 判据 | 期望 | 取数位置 |
|---|---|---|
| **B 生效：零 pin 拒绝** | `grep -c "reason=gpu_pin_budget"` = **0** | `server.log` |
| **defer 路径确实在起作用（B4-correct）** | 丢弃日志若出现，须为 `reason=gpu_pin_budget … (defer_waits=N timeouts=M ms_total=T)`；**期望 timeouts=0**、`defer_waits` 可 >0（说明瞬时压力被等待吸收） | `server.log` 的 `write_skipped` 行 |
| **挂起不再发生（r12 教训）** | `enqueue` 行数 ≥ 检查点数 且 server.log 持续增长；**不得**出现 `lease_timeout … idle_ms==held_ms` | `server.log` |
| **窗口化/钉住峰值** | 若判据①通过且 `defer_waits>0`，说明"等待放钉"已替代"丢弃"；无需窗口化（窗口化属 B1，未做） | 同上 |
| ① 零丢点 | `write_skipped` 计数 = 0（任何 reason 都不允许） | `server.log` |
| ② 可持续 | 每检查点 enqueue→durable p50/P95/max；μ ≤ λ/1.2；队列无正斜率 | `v4-durable`/`export-profile` |
| ③ 重启命中 ≥99% | `restore: cached=N all=M`，N/M ≥ 0.99 | `server-restart.log` |
| ④ 输出逐字节一致 | H(always，经预热+重启真命中) vs M(`--prefix_cache false`) 的 sha256 全等 | `output-ab-compare.log` |
| ⑤ 恢复字节一致 | 探针 PROBE PASS（冻结版复验） | `run-*-routeb-probe.log` |
| ⑥ 独立审计 | rc=0 且 `missing_refs=0`、`orphan_leaked=0`、`catalog_journal_consistent=true` | `audit.log` |
| ⑦ SELFCHECK | `unrestorable=0` | `server.log` |
| ⑧ 资源清零 | 无 ftllm、8081 空、GPU5–9 显存 0 | 停机后核对 |

## 四、失败与回退
- 任一硬门槛失败 ⇒ **看门狗立刻停机**（`stop_on_trigger.sh`：任何 `write_skipped` 即触发）⇒ 保留证据 ⇒ 报告 ⇒ 等指令；**不得抢救式续跑**。
- 若 B 后仍出现 `gpu_pin_budget`：说明窗口化没覆盖该路径（例如跨请求 cacheLen=0 的整段路径未走窗口循环）⇒ 先只读定位，再决定是否用**退路 A**（显式 `FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB`，必须标注为退路）。
