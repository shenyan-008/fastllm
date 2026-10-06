# SSD 写入核心 · 修订版可执行方案 v3（2026-10-02，用户已批准）

> 依据：①`SSD_CACHE_REWRITE_PLAN.md`（89 KB，md5 `061d26252b15488617f5b172808d3928`）逐条对账；
> ②业界只读调研（vLLM `08e03df94028d5e7cff96bf569459d8d2b926d9e`、SGLang `f03a183719c9e7fb2bd528ed5c7e3b627d9df92d`、LMCache `1a4b40b1d79b0e76244f127f96ee0982f8bd270f`、Mooncake/Dynamo `main`）；
> ③写入路径逐阶段归因（r9 真机日志 + 独立探针）。

## 0. 一句话结论
**保持 interval=256 不变**（SGLang `mamba_track_interval` 默认也是 256）。病灶三个，全部与硬盘无关：
1. 写路径并发度 = 1（vLLM 16 写线程 / LMCache 4；我们 `Work()` 单线程）；
2. 过载即丢弃（`disk_prefix_write_coordinator.cpp:733` "拒绝而不是排队" + `qwen3_5_persistent.inc:1284` 写死 `queue.size()>=16`）；
3. 每个检查点全量重写（含线性/循环状态与 DFlash 草稿窗口；业界无人写整条前缀的循环状态）。

## 1. 必须先纠正的既有事实错误
| 错误 | 实测 | 影响 |
|---|---|---|
| `qwen3_5_persistent.inc:68` 注释"3.3–3.6 KB/token ⇒ **0.9 MB/检查点**" | **≈190 MB/检查点**（4 份独立日志：190.3/190.9/190.3/188.9） | 所有基于 0.9 MB 的预算/配额/钉住推演全错 |
| "并行哈希是瓶颈" | `HashPackPool` 默认**未启用**（`RequestedHashWorkers()` 无 env 返回 0 = inline）；代码内 A/B 实测池为**负收益**；业界也无人做并行哈希 | 该方向砍掉；现存"切 W 份"实现与旧 A/B 记录冲突，需**实测一次**再定 |

关键量化：写盘需求 **≈267 MB/s**（368 token/s ÷ 256 × 190 MB）；现有单写者上限 **≈203 MB/s**（独立探针）。
命中率：进程内 253,952/256,026 = **99.19%**（= 有效滞后 2048 字，即 8 块）；interval=256 的天然天花板 = 256,000/256,026 = **99.99%**。

## 2. 业界依据（每条附出处）
| 机制 | 出处 |
|---|---|
| 多写线程 / 读写分离 | vLLM `tiering/fs/thread_pool.py` `DualQueueThreadPool(n_read=16,n_write=16)`；`simple_kv_offload/disk_backend.py` 独立 store/load 线程；LMCache `local_disk_backend.py` `_DEFAULT_THREAD_COUNT=4` |
| 饱和时"推迟"而非丢 | SGLang `buffer_mode/pipeline.py` `if write_staged_tokens_ >= live_cap: break`；`max_staged_admission_defers=32` |
| 饱和时"淘汰旧对象" | LMCache `submit_put_task` 的 `get_evict_candidates`+`batched_remove`；Mooncake `disk_eviction_high_watermark_ratio=0.90`/`low=0.80` |
| 水位用延迟比率 | vLLM `tiering/backpressure.py` `LOCAL_HIGH_WATER_S=0.010`（s/MiB）、`ThrottledDropPolicy(ramp_factor=2.0)` |
| 循环状态只在边界/增量写 | vLLM `use_replayssm`（"skip the per-step full-state store, writing the checkpoint back only on flush"）、`mamba_cache_mode="align"`；SGLang `unified_cache/components/mamba.py` `BACKUP_STORAGE` 只写尾部页（`TRAILING_PAGES`）、`mamba_track_interval=256` |
| 增量链式哈希 | vLLM `hash_block_tokens(hash_function, parent_block_hash, curr_block_token_ids, extra_keys)` |
| **我们已达标、不必再投入** | group commit（`disk_prefix_cache.cpp:2355/3430/3933` 整批一次 fdatasync）；O_DIRECT；io_uring（Mooncake 默认 `use_uring=false`） |

## 3. 用户已拍板的 6 项（2026-10-02，"全按建议"）
1. **§7.4 过载策略 = B′**：SGLang 式"推迟"＋LMCache 式"淘汰最旧未被引用的缓存对象"，**不丢新检查点、不无界推迟**。
2. **R4 状态增量**：接受，但必须配"每 8 个检查点一个全量自愈点"＋故障注入验证。
3. **`STRICT_WRITE_VERIFY` 保持默认开**（方案 §0.5 不降低校验）；仅在压力验收配置下用 env 临时关。
4. **v3 旧根：明确"不管"**（从 §17.2⑥ 与 §12 硬门槛移除；`legacyRoots` 不再要求挂载）。
5. **FORMAT 文本保持 `fastllm-prefix-v4 manifest-tree-1` 不动**，仅在文档标注"实际布局已为块链"（避免与已落盘数据不兼容）。
6. **验收负载回正**：runner 固定 `host_limit=2048`、GPU pin 用默认 `min(256MiB, 池/10)`（r9 曾抬到 2048 MiB，需回正）。

## 4. 批次与顺序（一次实现、一次验收）
| 批次 | 内容 | 文件 | 并行关系 |
|---|---|---|---|
| **W1 写核心** | R1 并发写 + R5 actor 去白干（去逐对象 SQLite 查询、去 O(n²) `IsPending`、零拷贝装配）+ ⑧跨检查点流水线重叠 + A2 统计补全 | `.inc` / `coordinator.*` / `cache.cpp` | 与 W2/W3 并行 |
| **W2 工具测试** | A1 审计适配块链 root + A3 CPU 补测（LOCKED 骨架/ENOSPC/packed-log-1 黄金/捕获栈断言/K 槽交错）+ ⑥drain 测试 | `测试/ssd_audit_cache_v4.py`、`evidence/tools/` 副本、`test/basic/*` | 与 W1/W3 并行 |
| **W3 runner** | D1 runner 契约（`--run-dir/--repo/--library/--baseline-manifest/--matrix/--resume-from/--final-250k`、状态文件、baseline 绑定）+ ④`/proc/maps` 加载副本核验 + ⑩packed-log-2 只读定性 | `测试/ssd_write_acceptance.py`、`test/api/` 新文件 | 与 W1/W2 并行 |
| **验收批 α** | **统一一次编译**（`fastllm_tools` + 全部 CPU 目标，含 597 行 Route B 单测）→ CPU 全绿 → 提交 | — | 必须等 W1/W2/W3 收工（单一构建目录） |
| **W4 准入批** | R2 defer（`Submit` 排队化 + `max_submit_defers=32` + 去 16 队列硬上限）+ R3 淘汰最旧未引用对象 + R7 水位改延迟比率 + ①§8 去重生产接线 | `.inc` / `coordinator.*` | **必须等 W1 编译验收通过**（同文件） |
| **W5 恢复批** | R6 fsync 攒批/块只串化一次 + ②reader epoch +（可选）⑦§6.1-4/§10.3 合并 | `cache.cpp` / `coordinator.*` | 必须等 W4 |
| **W6 条件批** | **R4 状态增量**（每 8 点全量自愈点） | `.inc` / `cache.cpp` | **先量 R1 是否已够 μ≥λ/1.2；不够才做** |
| **冻结** | 候选冻结提交 + 源码/库 SHA256 | — | 所有产品改动之后 |
| **GPU 一次** | §17 七行矩阵 + 输出一致性对照 + 一次 250K | — | 冻结后连续做完，**期间禁止编译** |
| **收尾** | E1 文档同步（§9/§10.1/§21/§22/§23/§1.1）+ 证据归档 + 资源清零 | — | 可与前序并行，最终 |

**为什么这样切**：①同一批次的改动落在同一组文件，分开改会互相覆盖、重复编译（浪费 token）；②不同批次之间文件重叠，**不能并行改**；③构建目录只有一个、GPU 只有一套，编译与验收必须串行。

## 5. 验收判据（硬门槛，缺一不可）
1. **零丢点**：`skipped/degraded/failed = 0`（`queue_limit`、`ssd_d2_submit`、`host_budget_*` 全部为 0）。
2. **可持续**：消费能力 μ ≤ λ/1.2，且**尾部 max 不超线**，队列无持续正斜率；报告高水位。
3. **重启命中 ≥99%**（当前 56%＝143,360/256,026）。
4. **输出逐字节一致**：`测试/ssd_output_ab.py`，H（always 命中）vs M（never 命中），同输入 `temperature=0`，输出文本 sha256 全等（**当前 v4/Route B 版本尚未跑过**）。
5. **恢复字节一致**：按链恢复的 KV 与写入时逐字节相同（探针已过，需在冻结版本上复验）。
6. **独立审计通过**（工具需先适配块链 root）。
7. **自检** `FASTLLM_PREFIX_CACHE_SELFCHECK`：`unrestorable=0`（已发布 == 可恢复）。
8. **资源清零**：无进程、端口空、GPU5–9 显存归零。

## 6. 不做的事（明确排除）
- **并行哈希池**：A/B 实测负收益，业界无人做（现存实现实测一次后再定去留）。
- **io_uring**：Mooncake 亦默认关闭；group commit/O_DIRECT 我们已达标。
- **v3 旧根挂载**（拍板第 4 项）。
- **改 FORMAT 文本**（拍板第 5 项）。
- **加 store 写者**：v4 控制日志仍单 actor 独占（方案 §11.1）；并发只加在"拷贝/哈希/编码/组批"。

## 7. 如实标注的不确定点
1. "R1 提升 2–4×"是依据业界默认并发度的**估算**，本代码上**尚未实测**；因此设"先量再决定 R4"的硬步骤。
2. 旧实测 `stress-256-c8-hl128` 仅 10.6 MB/s（同机 512 间隔为 143–158 MB/s）**必须复现并解释**，否则"保持 256"缺落地依据。
3. r9 的 6×`ssd_d2_submit` 只有次数与重试循环，**根因未定位**；W4 前需先诊断（方案 §22.3 纪律）。
4. 计划 `§5.1g packed-log-2` 在本基线 grep 为 0 命中 ⇒ 计划与代码基线不符，待 W3 只读定性。
5. 旧 P5 矩阵冻结候选 `65d7791d` 在三个 worktree 均不可解析 ⇒ 旧矩阵**不得继承**。
