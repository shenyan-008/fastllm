# SSD 前缀缓存「命中路径延迟」问题清单（2026-10-05 实测定案）

> **起因**：用户 256K 实测中发现「请求完成后等了几分钟，再次请求仍要等很久才开始计算」（GPU 长时间 0% 空闲）。
> **本文件是仓库内一手记录**（依据 `EXPERIENCE.md` 硬规矩 R4：有效数据必须落盘为**仓库内**文件；项目根的 `EXPERIENCE.md` 不在 git 内，不能作为唯一载体）。
> **状态：5 条问题全部未解决**，等待用户批准改造方案。
> **合同纪律**：本轮实机跑（`build-rewrite/ssd-throughput-v4/user-test-256k-a1/`）结束前**不得 commit**（跑中零提交），本文件先以未跟踪状态落盘。

---

## 0. 现场实测（2026-10-05 01:13–01:19，服务 pid=200539）

| 项 | 实测值 |
|---|---|
| 缓存目录 | `/mnt/nvme/ssd-prefix-cache-v4-fresh-1` |
| 落盘单价 `accept_to_durable_ms` | n=**86**，中位 **4613 ms**，p90 **7582 ms**，max **8872 ms**，**合计 389.4 s** |
| 单请求检查点数 | **1–19** 个（每检查点 = 2048 token） |
| 关键窗口 | **01:16:29–01:18:53 GPU5-9 利用率全 0%（约 2.5 分钟）**，同期 CPU **440–450%**、缓存目录 14366→14727 MB 仍在增长 ⇒ 在写盘 + 新请求被挡 |
| 采样证据 | `build-rewrite/ssd-throughput-v4/user-test-256k-a1/monitor-samples.log` |
| 门①⑪ | `write_skipped=0`、`degraded=0`（未破） |

---

## P1 · 读侧「无界等待」位于请求关键路径（主因）—— **已验证**

**调用链（逐行）**
```
src/models/qwen3_5_persistent.inc:2683   const auto lengths = store->CheckpointLengths(family, allTokens.size()-1);
src/utils/disk_prefix_cache.cpp:4779     DiskPrefixV4Store::CheckpointLengths(...)
src/utils/disk_prefix_cache.cpp:4782         impl->DrainForRead();      // §④ 读侧收尾：必须看到"已受理"的提交
src/utils/disk_prefix_cache.cpp:3457     void DrainForRead() { ... ReapPending(drainError, nullptr); }
src/utils/disk_prefix_cache.cpp:2770     bool ReapPending(...) { for(;;){ ... WaitResult(head->result, ...) ... } }
src/utils/disk_prefix_cache.cpp:2686         result->done.wait(lock, [&]{ return result->finished; });   // 无超时
```
- 等的是 **pipeline 里每一笔在途（已受理未落盘）提交**，**没有相关性过滤、没有超时**。
- `.inc:2683` 在 **内存命中判断之前**无条件执行（`.inc:2698` 的 `if (length <= memoryLength) continue;` 在后）⇒ **内存已命中的请求也要付这笔等待**。
- 读路径本来只认**已发布**提交：`cache.cpp:4787-4790` 的 SQL 为 `JOIN roots r ... WHERE r.live=1`；注释 `:4183` 明写「候选集合是 `roots WHERE live=1`——已经 COMMIT 的存活检查点」⇒ 对「前缀不同的新请求」，这段等待**无收益**。

**影响**：长上下文时新请求干等数十秒至数分钟、GPU 空转，直接抵消「开缓存更快」的卖点（A2）。

---

## P2 · 写尾巴长（请求返回 ≠ 落盘结束）—— **已验证（含 1 处外推）**

- 实测：请求之间 `enq/dur` 继续增长（65→80→86）⇒ 写尾巴**跨请求持续**；86 个检查点合计 **389 s** 落盘工时。
- **外推（未实测）**：256K 请求 ≈ **128 个检查点** × 4.6 s ≈ **10 分钟**写尾巴。
- 检查点粒度 = **2048**（= chunked prefill 步长），与 `--prefix_cache_checkpoint_interval 256` 无关（`SESSION-LEDGER-20261004.md` 已实证）。

---

## P3 · 写流水线吃满 CPU 并与请求争抢 —— **已验证**

- GPU 0% 的窗口内 CPU 一直 **440–450%**（4 个 worker；实跑日志 `write workers = 4`，源码 `.inc:454 RequestedWriteWorkers()`）。
- 每检查点含 **48 层线性注意力状态快照拷贝**（≈151 MiB/次，出处 `EXPERIENCE.md` §24 条目，**该数值未实测**）。

---

## P4 · 写量超设计上限 —— **已记录（沿用既有结论）**

- 写盘需求 ≈**267 MB/s** ＞ 单写者上限 ≈**203 MB/s**（PLAN-v3 §0，已记入 `EXPERIENCE.md`）。
- W1 已把写并发 1→4，但单位检查点仍 **4.6 s**。

---

## P5 · 设计偏离：业界把 offload 移出请求路径 —— **对照项（出处待子代理补全）**

- vLLM 官方原文（已记入 `EXPERIENCE.md`）：KV offload 的延迟 **"is not user-facing"**、请求**不必等** offload 完成。
- 我方把「等落盘」放进请求路径 ⇒ 本轮改造要消除的正是这一点。

---

## 解决方向（候选，待子代理调研回报后定稿）

| 方案 | 做法 | 代价/风险 | 改动量 |
|---|---|---|---|
| **A（推荐·主）** | 读侧只等「与本次查询相关」的提交（按 family/kind/长度区间/key 过滤 pipeline） | 低：语义只对相关 key 保持 | 中 |
| **A′（推荐·辅）** | 给等待加**上限**（如 200–500 ms），超时按 miss/不恢复处理，并计数可观测 | 低：最坏少命中，**不脏数据** | 小 |
| C（彻底） | 拆分「发布」与「重载荷写」：读只等发布 | **高**：动一致性核心，须重验缓存完整性红线 | 大 |
| D（零代码缓解） | 打开现成写门槛 `FASTLLM_PREFIX_CACHE_WRITE_MIN_REUSE` / `..._MIN_CONTEXT_TOKENS`，减少写量从而缩短尾巴 | 中：短请求存档变少 | 零（改 env，需重启） |

---

## 验证方式（**禁止长跑**，依 AGENTS.md 跑前判定）

- **T0**：store 级探针（无 GPU、秒级）——量「新请求等待时长 vs 写尾巴」、相关/不相关提交的差别。
- **T1**：压缩配置短跑（1–2 分钟）——验端到端 GPU 空闲窗口是否消失。
- **T2**：真实配置长跑**只允许一次**，且须另行获批。

---

## 未取得（不得当作已知）

1. 每条请求"等了多久"的精确毫秒分解（需插桩计时）。
2. `accept_to_durable_ms` 的**分段占比**（快照拷贝 / 哈希 / 对象校验 / journal fsync / SQLite 提交 / actor 串行）——待子代理 `6a09739f` 只读取证。
3. 151 MiB/检查点快照的实测值。

---

## 关联子代理（2026-10-05 派出，后台）

| id | 职责 |
|---|---|
| `4fec0092` | vLLM：offload 请求路径语义、`store_threshold`、store deferral、一致性如何不阻塞 |
| `d55dd149` | SGLang HiCache：分层写策略、是否阻塞、bounded queue、prefetch |
| `eb8c024c` | LMCache / Dynamo KVBM / TensorRT-LLM：落盘形态、在途限流、有界背压、淘汰策略 |
| `6a09739f` | 本项目内部只读取证：等待链、落盘分段、既有结论核对 |

回报后由主代理汇总：**业界对照（带可点开出处）＋ 解决方案（文件:行号 / 改动量 / 风险 / 回退路径 / 验证方式）**。

---

## 7. 子代理 S4 只读取证结果（2026-10-05，id `6a09739f`；全程未改文件、未碰进程）

### 7.1 等待链补充确认（P1）

- 请求入口链：`basellm.cpp:1927 model->PreparePersistentPrefixCache(ctx)`（qwen3_5 侧 `qwen3_5.cpp:23228`）→ `.inc:3122 / :2643 Prepare` → `.inc:2683 store->CheckpointLengths` → `disk_prefix_cache.cpp:4779` → `:4782 DrainForRead` → `:2770 ReapPending` → `:2679 WaitResult` → `:2686 done.wait`。
- ① 等的是 **FIFO 里全部在途作业**（`ReapPending` 只认队首、循环弹空 `:2770-2800`；深度上限 `kPipelineDepth=2`）；② **无相关性过滤**（`DrainForRead` 传 `nullptr`，`:3461`）；③ **无超时**（`:2686` 无条件 `wait`，pipeline 路径无 `wait_for`/deadline）；④ **内存已命中也要等**（`qwen3_5.cpp:23222` 守卫 `cacheLen!=0` ⇒ 进入时恒为 0，内存 paged 查询在其**后**）；唯一跳过＝短提示门槛 `.inc:2658`（<16384 token 连 `Ensure` 都不调）。
- **未取得**：单次 lookup 触发 drain 的次数（`reap_wait_count` 只在 Profile JSON 里）。

### 7.2 落盘分段（P2 的"时间花在哪"，n=84，取自 server.log 末条 `v4-store-cum`）

| 段 | 每检查点 | 占比 |
|---|---|---|
| `prep_exec_ms` | **2213 ms** | **49.7%** |
| └ 其中具名子段合计（ref_walk / pack / assemble / metadata_encode / precheck） | ≈93 ms | — |
| └ **主体＝备菜线程首步 `WaitResult(上一笔 actor)`（`cpp:3010-3021`）＝ actor 串行等待** | 其余 | — |
| `prep_queue_ms` | 772 ms | 17.3% |
| `actor_exec_ms` | **1472 ms** | **33.0%** |
| └ `object_write_ms` | 1062 ms | 23.8% |
| └ `object_verify_ms`（逐对象 SHA256） | 401 ms | 9.0% |
| SQLite `catalog_ms` | 6.7 ms | 0.15% |
| journal write / sync | 120 / 106 ms | **已含在 object_write 内，不可叠加** |

- 三项和 **4457 ms ≈ 中位 4613 ms**（自洽）。
- **结论（已验证）**：写路径**实际是串行的** —— 备菜线程在等上一笔的 actor 完成；即使 `write workers = 4`，单位检查点仍 ~4.6 s。
- 快照拷贝（D2H/pack）发生在 **accept 之前**（`acceptNs` 在 `cpp:2841`），**不计入** `accept_to_durable_ms`。
- **未取得**：`prep_exec` 内"等 actor"与"备菜自身工作量"的精确拆分（需 `reap_wait_ms`，cum 行未打印）；`max 8872 ms` 的单笔归因。

### 7.3 既有结论核对（避免重复调研）

- **仍有效**：`SESSION-LEDGER:439`（读入口先 DrainForRead）、`:347-349`（256K 卡落盘时延；T1 PASS 不可外推）、`:340`（drain 未超时 PASS，本轮同）、`ONE-RUN-CONTRACT:96-97`（门② p99≤10s）、`:88`（门⑦ 3.46 s/检查点）、`EXPERIENCE:230/275/464`、`PLAN-A-VERIFICATION:22/67/127`。
- **已推翻 / 不可外推**：`EXPERIENCE:233`「写盘照做、只是被藏，`actor_wait_ms=0`」⇒ 256K 下读侧 drain 把在途写重新暴露成**秒级等待**；`SESSION-LEDGER §15.2` 上轮 256K `p50=2094.8 / p99=11182.1` 与本轮 4613 ms **量级不同，不可混用**。
- `EXPERIENCE:366`（DrainForRead→ReapPending 会等 pipeline 内作业）正是本机制；其"窗口是微秒级"指 `FlushObjectGroup` 间隙，**非本议题，未证伪**。

### 7.4 T0 探针设计（仅设计，待批准后实现）

- **A** 证「读＝等全部在途、无过滤」：提交两笔大检查点（不同 key/family）后、未 durable 时，另一线程调 `CheckpointLengths`/`LiveBytes`，比对返回时刻与两条 `v4-durable` 的 wall，断言**两笔都被等到**。
- **B** 证「无超时」：注入慢 actor（复用现有 fault/env 通道），断言读阻塞**超过设定秒数仍不返回**。
- **C** 拆 `prep_exec`：取 profile 的 `reap_wait_ms` / `reap_wait_count` / `commit_reap_ms` 增量，与 `prep_exec` 相减，得备菜线程自身工作量。
- **D** 证先后顺序：对 `DrainForRead` 加只读调用计数（或 gdb watchpoint），断言每次读入口必先 drain；模型层顺序已由 7.1 的行号证明，store 级不复现。

---

## 8. 子代理 S2 只读取证结果：SGLang HiCache（2026-10-05，id `d55dd149`；jsDelivr 直读 @main 原文）

### 8.1 写策略（原文）

- 三策略语义（`docs/docs/advanced_features/hicache_design.mdx`）：**write_through**="Every access is immediately written back to the next level."；**write_through_selective**="Data is written back only after the access frequency exceeds a threshold."；**write_back**="Data is written back to the next level only when it is evicted from the upper level."
- 默认值 = **write_through**（CLI）：`python/sglang/srt/arg_groups/fields/memory.py` → `hicache_write_policy ... = "write_through"`；controller 内部兜底默认是 `write_through_selective`（`cache_controller.py` L306），被 CLI 覆盖。
- selective 的阈值实现 = **2 次命中**：`unified_radix_cache.py` → `self.write_through_threshold = (1 if get_memory().hicache_write_policy == "write_through" else 2)`

### 8.2 是否阻塞请求（**默认路径非阻塞**）

- L3 写**只入队即返回**：`hybrid_cache_controller.py` → `self.backup_queue.put(operation)` + `return operation.id`，由后台 `backup_thread_func` 消费。
- write_through 是"异步写 + 延迟发布"：ack 前节点不算已缓存；调度器每步用 **`event.query()` 非阻塞轮询**，不 `synchronize`（`unified_radix_cache.py` 的 `_count_ready_acks`）。
- **存在"无超时死等"，但只在 `write_back` 策略 + 淘汰路径**（新请求要显存时）：`unified_radix_cache.py` L3247 原文 *"Blocking: submit what is still queued, then wait for every ack."* → `while self.ongoing_write_through: ... ack.finish_event.synchronize()`（**无 timeout**）；调用点 `_evict()` 与 `backup_node_for_write_back()`。
- **无有界队列/无背压**：队列均为无 `maxsize` 的 `Queue()`；间接背压靠 host lock ref（L3 未 ack 则 host 页不可释放）。
- **全量 drain 仅用于破坏性操作**（`scheduler.py` 原文："HiCache: in-flight async ops (GPU↔Host↔L3) must drain before destructive operations like attach/detach/flush_cache."）——**不针对每个请求**。

### 8.3 预取（prefetch）

- 触发阈值 **256 tokens**、默认策略 **timeout**（`memory.py` `hicache_storage_prefetch_policy ... = "timeout"`；`cache_controller.py` `prefetch_threshold = 256`）。
- 三策略：**best_effort**="Terminates immediately when GPU can execute prefill computation, with no waiting time"；**wait_complete** 等全部完成；**timeout** 折中。
- 超时公式（文档）：`timeout = min(prefetch_timeout_max, prefetch_timeout_base + prefetch_timeout_per_ki_token * num_token_to_fetch/1024)`，文档默认 base=2s / per_ki_token=0.1s / max=30s；**代码默认不同**（base=1.0、per_page=0.25），且**代码里未找到 max 上限（未取得）**。
- wait_complete 会 gate TTFT（`cache_controller.py` 原文："Prefetch staging is latency-critical (wait_complete gates TTFT)"）。
- 页大小：文档原文 "Larger page sizes reduce metadata overhead and improve I/O efficiency … but may lower the cache hit rate when only part of a page matches"。

### 8.4 可借鉴点（对我们的场景）

1. **落盘只入队、后台线程消费，请求线程绝不 synchronize**；进度用线程安全队列 + `event.query()` 轮询。
2. **把"等在途落盘"从请求线程移到分配器**：用 host 页引用计数做背压（写未 ack 不许释放/复用），失败走 drop/decline/park 分支而**不死等**。
3. **默认别用 write_through**（每 checkpoint 都写）；改 **write_through_selective（hit-count ≥ 2）** 可显著削减 SSD 写量 ⇒ 直接缓解"落盘数秒"（对应我方 P2/P4，且与我方已实现的 `WRITE_MIN_REUSE` 开关同构）。
4. **给 drain 加边界**：仅在 attach/detach/flush 这类破坏性操作前 drain；请求路径改用**带超时**的策略 + 线性超时公式。
5. **命中判定分两级**：L1/L2 用精确元数据，L3 实时 exists 查询；命中长度超阈值才触发预取，避免小命中也打 SSD。
6. 预取与 prefill 重叠，优先 **best_effort（不阻塞）**。

### 8.5 未取得

- `prefetch_timeout_max` 在 main 代码中的实现位置；官方对"SSD 单次落盘秒级"的专门建议；文档 0.1s 与代码 0.25s 的取舍说明。

---

## 9. 子代理 S3 只读取证结果：LMCache / Dynamo KVBM / TensorRT-LLM（2026-10-05，id `eb8c024c`）

### 9.1 LMCache（已验证）

- **`min_retrieve_tokens`**（env `LMCACHE_MIN_RETRIEVE_TOKENS`）默认 **0=禁用**；命中 token 数 < 阈值时**跳过 retrieve 让引擎重算**，但命中数仍传给 `skip_leading_tokens` 以避免重复落盘。出处 `lmcache/v1/config.py` 原文：*"If hit tokens < min_retrieve_tokens, skip retrieve but the actual hit count is still used for skip_leading_tokens to avoid re-storing existing chunks. Default is 0 (disabled)."*；适用场景（文档）：小载荷传输延迟显著 / 命中率低且重算更快 / 减少边际命中的无谓 I/O。
- **`--chunk-size` 默认 256**；**`--max-workers` 默认 1**，`--max-gpu-workers` / `--max-cpu-workers` 分池，且*"Requests from the same vLLM instance are always dispatched to the same thread, eliminating GPU transfer lock contention."*
- **L2 FS adapter 落盘形态**：一个对象一个 `.data` 文件 + **写 temp 后原子 rename**（`aiofiles.os.replace(temp, final)`）；`use_odirect` 默认 False；`read_ahead_size` 默认 None。
- **`--l2-prefetch-max-in-flight` 默认 8**（有界在途额度）：*"Limits how many in-flight loads the PrefetchController may issue at once, preventing excessive L1 memory pressure."*
- `--eviction-policy` = LRU/ARC/IsolatedLRU/noop（required）+ `trigger_watermark` **0.8** + `eviction_ratio` **0.2**（按比例淘汰，非"过载即丢最新"）。
- **未取得**：FS adapter 的写是否在请求线程触发。

### 9.2 NVIDIA Dynamo KVBM（已验证）

- **CPU tier 必须 ≥ GPU tier**，原文（Warning）：*"Set the CPU cache larger than the engine's GPU KV cache … If the CPU cache is smaller than the device cache, KVBM churns (offloading blocks after every forward pass) and you may see performance degradation."*；规则：`DYN_KVBM_CPU_CACHE_GB >= 100`、`DYN_KVBM_DISK_CACHE_GB >= DYN_KVBM_CPU_CACHE_GB`。
- `offload.g2_to_g3` 策略 `pass_all / presence / presence_lfu`（AND 逻辑），**`min_lfu_count` 默认 8**。
- 转移由**异步**编排（*"Asynchronous transfer orchestrator with per-path queues"*）；**官方没有一句直述"不阻塞请求路径"（未取得）**，B3 属推断。

### 9.3 TensorRT-LLM（★与 P1 最直接的对照；机制出自**未合并 PR #16252**，属提案态）

- 原文①：`// Per-slot serialization + bounded-queue backpressure: a retained spill is never dropped (the drop gate runs at eviction) but still waits here for room…`
- 原文②（头文件）：`//! True if the async write queue is at capacity. The eviction gate (reclaimSecondaryBlock) checks it to shed best-effort spills under writer saturation; retained spills are never shed -- they backpressure.`
- **在哪里等**：`enqueueDiskWriteCommon` 的 `mDiskQueueCv.wait(...)`，由 `spillToFile` 调用 ⇒ 是**生产 spill 的调度/请求线程**在等；放行条件 = `slotClear`（同一 slot 无在途写＝per-slot 串行）**且** `hasRoom`（队列 < `TLLM_KV_DISK_WRITE_QUEUE` 默认 1024；写线程 `TLLM_KV_DISK_WRITERS` 默认 1）。
- **★读侧对照（直接命中我方 P1）**：`loadFromFile` 的同步兜底会对每个 pool `waitForDiskSlotWrites()` 干等；**一旦启用 reader 池（`TLLM_KV_DISK_READERS`），等待就被搬到 reader 线程**，原文：
  `// A just-spilled slot may still have its write queued; wait it out before reading -- but HERE on the reader, not on the scheduler in loadFromFile. The owning request stays parked via isBlockReadPending until this read lands, so the engine loop is never blocked behind the writer queue.`
- 可借鉴：① 读侧等待放 **reader 线程 + 请求 parking**，绝不在请求线程同步等（对应的标志位/状态机：`isBlockReadPending` / `areBlocksReady`）；② 在途额度有界可配（LMCache 8 / TRT 1024）；③ 分级"best-effort 可丢 / retained 不可丢"；④ LMCache 的 `min_retrieve_tokens` 让边际命中直接重算；⑤ 一对象一文件 + 原子 rename，读侧天然不与写竞争同一文件。

---

## 10. 解决方案草案（**尚未实施**；待 vLLM 子代理回报后定稿）

### 10.0 目标（按用户可用性排序）

1. **请求路径不再等落盘** ⇒ 消灭 GPU 0% 空闲窗口（当前实测 2.5 分钟级）；
2. **写尾巴变短**（削减写量 + 消除写路径串行）；
3. **不动缓存完整性红线**（字节零偏差，`EXPERIENCE.md` 用户红线）；
4. 全程**可回退、可观测**，每步单独验证。

### 10.1 改动包

| 包 | 内容 | 治哪条 | 业界依据 | 改动点 | 量 | 风险 | 回退 |
|---|---|---|---|---|---|---|---|
| **W-A** | 读侧 `DrainForRead` 收窄为"**与本次查询相关**的提交"+ 计数 | P1 | TRT-LLM（等待移出请求线程）、SGLang（drain 仅限破坏性操作） | `disk_prefix_cache.cpp` 的 6 处 `DrainForRead()` 调用点（`:4580/:4689/:4757/:4782/:5244/:5248`）、实现 `:3457`、`ReapPending` `:2770` | 中 | 中（过滤写错可能读到未发布数据；但读路径本就只认 `roots live=1`） | 加 env 开关默认关，出问题 `=0` 恢复现状 |
| **W-A′** | 给等待加**上限**（建议 200–500 ms），超时按"本次不恢复"处理并写 `retrieve_drain_timeout` 计数 | P1 | TRT-LLM bounded queue、SGLang `timeout` 策略 | 同 W-A | 小 | 低（最坏少命中，不脏数据） | env 关闭＝无限等待（现状） |
| **W-B1** | 消除写路径**串行**：备菜线程首步 `WaitResult(上一笔 actor)`（占 `prep_exec` 的 49.7%）改为多作业不互等 | P2/P4 | TRT-LLM per-slot 串行仅限同 slot；SGLang 后台线程消费队列；LMCache 分池 worker | 备菜/actor 流水：`disk_prefix_cache.cpp:3010-3021`、actor 认领段 | 中~大 | 中（并发提交需保序/序号分配） | 独立分支 + env 开关，T0 回归 |
| **W-B2** | 评估 `object_verify_ms`（9%）与 `object_write_ms`（23.8%）并行化；**不得放宽任何校验** | P2 | 本地取证 | `cpp:3703/3777/4330` 一带 | 中 | **高（碰完整性红线）** | 开关回退 + 字节级回归 |
| **W-C** | 写量门槛：默认打开 `WRITE_MIN_REUSE=2`（等价 SGLang `write_through_selective`）与/或 `MIN_CONTEXT_TOKENS` | P2/P4 | SGLang（hit≥2 才写）、Dynamo `presence_lfu`(min_lfu_count=8)、LMCache `min_retrieve_tokens`、vLLM `store_threshold` | `.inc:207-208/1671/1674`（**已实现，默认关**） | **零代码（改 env）** | 中（短请求不入盘 ⇒ 命中率下降） | env=0 立即恢复 |

### 10.2 建议顺序（每步独立可回退）

1. **W-C（零代码）先量**：`WRITE_MIN_REUSE=2` → T1 压缩短跑（1–2 分钟）量"写量 / 写尾巴 / 命中率"变化；
2. **W-A′（小改）**：有界等待 + 计数 → T0 探针证"新请求不再无限等"；
3. **W-A（中改）**：读侧只等相关提交 → T0 + T1；
4. **W-B1（中大改）**：解掉写路径串行 → T0 回归 + T1；
5. **W-B2 最后评估**（碰红线，需单独批准 + 字节级回归）。

### 10.3 验证与纪律

- **T0**：store 级探针（§7.4 的 A–D，秒级、无 GPU）；**T1**：压缩配置短跑 1–2 分钟；**禁止用长跑做定位**；T2 长跑只允许一次且须另行获批。
- 每步先给"改动前状态 + 回退路径"，改后跑 T0/T1 并**核对缓存字节一致性**；跑中零提交；每步单独提交、单独报告。

### 10.4 未取得 / 待定

- vLLM 的 store deferral / `wait_for_save()` 细节（子代理 `4fec0092` 回报后补）；
- W-B1 / W-B2 的具体改动行号与工作量：需先做一次**只读代码走查**（可再派子代理）；
- `prep_exec` 内"等 actor"与"备菜自身工作量"的精确拆分（需 `reap_wait_ms` 探针）。

---

## 11. 子代理 S1 只读取证结果：vLLM（2026-10-05，id `4fec0092`；main 源码 + 官方博客直读）

### 11.1 请求路径不等待落盘（官方明确）

- 官方博客《Inside vLLM's New KV Offloading Connector》(2026-01-08)：https://vllm-project.github.io/2026/01/08/kv-offloading-connector.html 原文：*"Originally, the connector API was synchronous. Meaning that while vLLM was externally loading / storing KV values, the vLLM engine was blocked… vLLM 0.9.0 extended the connector API to support asynchronous loading and storing"*、*"the latency of KV offloading … is not user-facing … the user's request can be completed without having to wait for this transfer to complete."*
- **落盘"推迟到下一步"**：`vllm/distributed/kv_transfer/kv_connector/v1/offloading/worker.py` 原文：*"NOTE(orozery): defer the store to the beginning of the next engine step, so that offloading starts AFTER transfers related to token sampling, thereby avoiding delays to token generation."*
- 唯一会 wait 的点：**block 要被重新分配时**才对相应 job 做 fencing（`scheduler.py` → `self.worker.wait(jobs_to_flush)`），**不是每个请求全量 drain**。

### 11.2 机制与默认值（源码/官方文档）

- **`store_threshold`**：*"Min lookups before a block is offloaded"* —— **同一 chunk 被查询/使用达阈值才落盘**；源码 `cpu/spec.py` 注释：*"Values < 2 disable filtering (a threshold of 1 equals no filter; 0 is the default)."*；多层级里不支持（`tiering/spec.py`）。
- **`wait_for_save()`**：OffloadingConnector 的实现已变成"提交/入队"语义而非真等盘（PR #41945 已 merged：*"Store deferral is handled in get_finished()…"*）。
- **`n_read_threads` / `n_write_threads` 默认均 16**（FS 二级层）：*"Each thread group prefers its own queue but pulls from the other when its primary queue is empty…"*。
- **`max_offload_tokens`**（每请求）：只落盘前 N token；0 = 该请求完全不落盘；**实验性**。
- 其它：`blocks_per_chunk=1`、`eviction_policy=lru`、`offload_prompt_only=true`。

### 11.3 一致性 vs 不阻塞（三条互补机制）★

1. **查询不阻塞**：FS 层 lookup 异步存在性检查，未就绪返回 **RETRY**，调度器"下一步再试"（`tiering/async_lookup.py`：*"Non-blocking lookup called from the scheduler thread… None — result not yet available; retry next step."*）。
2. **"刚写完还没就绪"是新语义，不是死等**：`vllm/v1/kv_offload/base.py` 的 `LookupResult`：**HIT / MISS / HIT_PENDING（找到了但还不可读）/ RETRY**。
3. **只有真要复用同一块时才 fence**：`scheduler.py build_connector_meta` *"Flush jobs that contain re-allocated blocks"*，仅当待复用 block 命中 pending job 才 wait。
4. **落盘原子性**：`tiering/fs/io.py` `_store_block` 写临时文件后 `os.replace(tmp_path, dest_path)` ⇒ *"可见即完整"*；**源码未见 fsync**。

### 11.4 直接可借鉴 / 不适用

- **可借鉴**：① 落盘"入队 + 下一步提交"，读侧绝不为此 drain；**"丢一次 save 只是未来一次 cache miss"**（源码注释）；② `store_threshold`（出现≥2 次才落盘）是"长请求几十上百检查点"最直接的止血阀；③ **查询异步化 + HIT_PENDING/RETRY**，未就绪本步返回、不卡请求线程；④ 读写线程池分离（读是 prefill 时延敏感路径）；⑤ 临时文件 + 原子 rename（"可见即完整"）。
- **不适用/须改造**：① vLLM 的"查前缀"是同进程异步文件存在性探测，我们应做**内存索引 + 后台校验**，不能每次 stat 真盘；② 其 async 只覆盖 `cudaMemcpyAsync` 级别的 GPU↔CPU 搬运，**不覆盖真实 SSD 持久化/fsync/掉电语义**，而我方落盘单价中位 **4.6 s** 远超其假设 ⇒ **任何留在请求路径上的同步点都会导致 GPU 0%**；③ vLLM **不保证跨进程强一致、也不做 fsync 耐久性**，我方以 SSD 作为"重启后仍在"的一级缓存，必须自行补持久化语义。
- **未取得**：vLLM 官方"读侧强制 drain 且有超时"的原文（其 FS 层无全局 drain，只有定向 fence）；`n_read/write_threads` 的官方基准数字。

---

## 12. 方案定稿 v2（**尚未实施**；并入 vLLM 路线，取代 §10.1 的排序）

### 12.1 新增包 W-A″（vLLM 路线：**根本不等**，而非"等得更聪明"）

| 包 | 做法 | 依据 | 备注 |
|---|---|---|---|
| **W-A″** | 读侧查询改为**非阻塞**：未就绪即返回"pending/稍后重试"（对应 vLLM `HIT_PENDING`/`RETRY`）或直接**按 miss 处理**（放弃本次恢复、走重算） | vLLM `async_lookup` + `LookupResult(HIT/HIT_PENDING/RETRY)`；TRT-LLM "wait on the reader, request parked (`isBlockReadPending`)" | **正解形态**；但需要请求侧支持"park + 重试"，我方 `Prepare` 是同步接口 ⇒ **可行性需先做只读代码走查**（工作量未核） |

### 12.2 定稿排序（取代 §10.1）

1. **W-C（零代码，先量）**：`WRITE_MIN_REUSE=2`（= vLLM `store_threshold`、SGLang `write_through_selective`、Dynamo `presence_lfu`）→ T1 压缩短跑量"写量/写尾巴/命中率"；
2. **W-A′（小改，先止血）**：读侧等待加**上限**（甚至可先设 0 = 完全不恢复）→ T0 证"新请求不再无限等"；
3. **W-A（中改）**：收窄到"相关提交"，保住命中率的同时去掉无关等待；
4. **W-A″（中改，正解）**：异步查询 + pending/retry（须先只读走查可行性）；
5. **W-B1（中大改）**：解掉写路径串行（占 `prep_exec` 49.7%）；
6. **W-B2（最后，碰完整性红线）**：对象校验/写入并行化，须字节级回归 + 单独批准。

### 12.3 明确的可观测判据

- 成功标准（T1）：**GPU 0% 空闲窗口消失**（当前 01:16:29–01:18:53 长达 2.5 分钟）、新请求"从到达到首个 `[Prompt]`"的间隔显著下降、`write_skipped=0`/`degraded=0` 不变、缓存字节一致性通过；
- 代价口径：命中率变化必须如实报（W-C/W-A′ 都会牺牲部分命中）。

---

## 13. 精确分段与并行度真相（2026-10-05 01:40，回答用户四问）

### 13.1 末条 `v4-store-cum` 累计值 ÷ 84 检查点（真值）

| 段 | 每检查点 | 说明 |
|---|---|---|
| `object_write_ms` 89232.5/84 | **1062 ms** | 写 **185.3 MiB** 对象字节 ⇒ 有效带宽 **≈174 MiB/s（≈183 MB/s）**，与项目早先实测"store 单写者上限 ≈203 MB/s"同量级；而该盘顺序写 2.5 GB/s、写盘期间盘利用率仅 1.9–3.7% ⇒ **瓶颈是单写者 CPU 路径，不是磁盘** |
| `data_sync` 1924/84 | **22.9 次 fsync/检查点** | 周期性数据同步 |
| `object_verify_ms` 33726.3（校验 15563 MiB） | **401 ms/检查点**（185.3 MiB @ **461 MiB/s**） | 逐对象 SHA256 复算，已用 4 线程并行 |
| `prep_exec_ms` 185899.3/84 | **2213 ms（49.7%）** | 主体＝备菜线程等上一笔 actor |
| `prep_queue_ms` 64884.8/84 | **772 ms（17.3%）** | 排队，流水线深度仅 2 |
| `actor_exec_ms` 123620.5/84 | **1472 ms（33.0%）** | 含 write+verify（占 99.5%） |
| `journal_write_ms` / `journal_sync_ms` | 120 ms / 106 ms | 已含在 object_write 内 |
| `catalog_ms` 565.1/84 | 6.7 ms | SQLite |

> **数据更正**：我此前口头说过"每检查点 541 MiB"，那是**中途快照**；最终累计真值是 **185.3 MiB/检查点**（与 `ONE-RUN-CONTRACT.md §7.2` 的 188.8 MB/检查点一致）。

### 13.2 并行度真相（回答"不是做了并行吗"）

- **已并行＝模型侧备菜**：`FASTLLM_PREFIX_CACHE_WRITE_WORKERS` 默认 **4**、硬上限 **16**；`laneQueues` 4 条；**同一 `ExportState` 地址固定映射到同一 lane ⇒ 同一请求内串行**（`.inc:462`）。
- **未并行＝store 写者**：源码不变量注释原文——*"store 的写者仍只有'唯一备菜线程 + 唯一 actor'，本开关只并行模型侧的 D2H/哈希/打包/组批，**绝不增加 store writer**"*（`.inc:450-453`）；`kPipelineDepth = 2`（`disk_prefix_cache.cpp:2543`）⇒ 在途作业最多 2 笔。
- ⇒ **并行做在"准备"，串行做在"落盘"**；这就是"排队"的来源。

### 13.3 ★代码注释陷阱（必须记录，防下一任 AI 被误导）

- **实现**：`StrictWriteVerifyEnabled()` **默认开**（`src/utils/disk_prefix_cache.cpp:83-87`：未设 `FASTLLM_PREFIX_CACHE_STRICT_VERIFY` 即 `return true`）。
- **但同文件两处注释仍写"默认关闭"**：`:987-990`（*"[S1] 默认只做结构校验…若需要写盘时也逐对象重算，设 FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1"*）与 `:4106-4108`（*"写盘前的'逐对象重算 SHA256'**默认关闭**（方案 §22.4.4 乙案）…"*）。
- ⇒ **陈旧注释**（2026-10-01 把默认翻成打开时未同步修改，见 `EXPERIENCE.md:312`）；**待修正**（改注释属改产品代码，需批准）。

### 13.4 "写侧复算到底要不要开"的分析（结论：建议保持开）

- 关掉只能省 **401 ms/检查点（9%）**，**省不下质变**（大头是 2213 ms 串行等待 + 772 ms 排队 + 1062 ms 单写者）。
- **完整性兜底不依赖这个开关**（`:4106-4108` 注释自述）：① 摘要第一次由 `StoreBytes` 计算并写入对象表；② 读回路径 `Impl::ObjectBytes()` 读时逐对象 SHA256；③ 重建路径逐对象重算；④ 门⑦ SELFCHECK + 门⑥ 离线深审。
- **建议**：**保持开**（用户红线＝完整性零偏差）；若要省，正确做法是把"写前内存复算"改为"写后读回校验／交给已有离线深审"，属设计变更，需单独评估。

---

## 14. 姊妹文件（同目录，互为索引）

- **大白话汇总（给不熟悉项目的人/AI 先读）**：`ISSUES-20261005-PLAIN-SUMMARY.md` —— 含"是什么/什么毛病/为什么/业界怎么做/五步方案/验证纪律/术语小词典"。
- 本文＝技术细节版（§0–§13）：每条结论带 `文件:行号` 或实测数字；各家业界原文出处（vLLM §11、SGLang §8、LMCache/Dynamo/TRT-LLM §9、本地取证 §7）。
- 项目根 `EXPERIENCE.md` 最后一条是两者的摘要索引；`/mnt/nvme/LLM/0925/AGENT_HANDOFF.md` 末尾"2026-10-05 追加"一节也指向本文件。

---

## 15. 更正与强调：CPU 占用类问题同样是「必须治」（2026-10-05 01:55，用户质询后）

### 15.1 更正排序表述

上文把 **P3（写时吃满 4 核并与推理抢 CPU）** 与 **P4（空闲烧 4 核）** 排在"次要/附带"。**排序依据只是"能否解释用户看到的'发请求等几分钟、GPU 0%'"**：能直接解释的是 P1（无界等待）+ P2（写尾巴长）。
但 **P3/P4 是独立的真伤害**（拖推理、烧电），**必须治**，而且 **P4 可能反过来抬高 P2 的实测数字**（见 15.4）。**不得再把它们读成"不重要的可选优化"。**

### 15.2 P3：写盘的 CPU 占用（必须治）

- 实测：写盘窗口 CPU **440–450%**（4 个备菜 worker + 唯一 actor）；**同窗口 GPU 0%**。
- 危害：① 与推理**争 CPU**（推理侧 `FASTLLM_NUMA_THREADS=27`，机器共 **36 核**）；② 并发场景下**直接降低推理吞吐/抬高时延**（直接伤害"更快"这个目标）。
- 与根子 2/3 同源（串行 + 写得多 + 单写者慢），治根子会缓解它；**但不能假设它会自动消失** ⇒ T1 验证时必须**单独量"写盘期间推理的吞吐与延迟"**。

### 15.3 P4：空闲烧 4 核（独立问题，**根因未查明**）

- 记录：`EXPERIENCE.md`（2026-09-26）只做到排除 CUDA graph（开/关都 240–245%）；本次实测 **409–412%**；**根因未查明**。
- 危害：**白烧电**；**白占 4 个核**（36 核里占掉约 11%）；**本次测量期间（00:47–01:32）一直存在** ⇒ 可能拖慢写盘与推理。
- **不得编造原因**；必须用线程级采样定位（见 15.5）。

### 15.4 ★新增：测量污染风险（必须写进结论边界）

- 本次 `accept_to_durable_ms` 中位 **4613 ms** 是在"**空闲空转同时存在**"的情况下测得的；**现有数据无法把"写盘占用"与"空闲空转占用"分开** ⇒ **该数字有可能偏大**（偏多少未知）。
- **结论边界**：要拿到干净的写盘时延，**必须先查明并消除空闲空转**（或至少量出它在测量窗口内占了多少核）。

### 15.5 建议的排查（只读、低成本；**需用户批准**）

1. 起服后**空转**时：`ps -L -p <pid> -o tid,pcpu,stat,wchan:20,comm --sort=-pcpu` —— 看**哪几个线程**在烧、`wchan` 显示**卡在等什么**；再读 `/proc/<pid>/task/*/stat` 取每线程 `utime/stime` 增量，定位是"忙等"还是"在等锁/IO"。
2. 若环境能装 `py-spy`：抓 Python 调用栈（服务是 python 进程），直接看它空转时在跑哪段代码。
3. `perf` 被 `kernel.perf_event_paranoid=4` 挡住（`EXPERIENCE.md` 已记）⇒ 不可用。
4. **定位到再下结论**；是产品缺陷还是配置问题，**不猜**。

---

## 16. 问题总清单（2026-10-05 汇总；用户令"重新汇报到底都有哪些问题"）

> 证据来源：本文件 §0–§15（含实测数字与 `文件:行号`）、`SESSION-LEDGER-20261004.md`、`ONE-RUN-CONTRACT.md`、`EXPERIENCE.md`。
> 状态三档：**【有解法】**＝已知怎么治（方案见 §12/§15）；**【待拍板】**＝需用户裁决；**【未查明】**＝不得编原因。

### 一、用户直接感知到的问题（主诉）

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **A1** | **发请求后要等数分钟才开始算，期间 GPU 0% 空闲** | 实测窗口 01:16:29–01:18:53 约 **2.5 分钟** GPU 全 0% | **有解法**（§12 W-A/A′/A″） |
| **A2** | **"开缓存必须比不开快"未达成**：短请求更慢（4K **+22.0%**、6K +10.4%、16K +4.1%），长请求才快（60K **−20.2%**） | `SESSION-LEDGER §17` 的 H/M 同批对照（请求集 sha256 `ae4892af…`） | **有解法**（恢复门槛 `MIN_CONTEXT_TOKENS`／快照开销） |
| **A3** | **SSD 命中少、来得慢**：本次 19 条请求只命中 **4 次** | `server.log` 的 `CACHE-HIT` 4 条（14336/26624/… token） | **部分有解法**（粒度 + 内存遮挡，见 B6/B7） |

### 二、造成 A1 的机制问题

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **B1** | **请求路径上有一个"无界等待落盘"**：无超时、无相关性过滤、且位于内存命中判断**之前**（内存命中也要等） | `.inc:2683`→`cache.cpp:4779/4782`→`:3457`→`:2770`→`:2686 done.wait`（无 timeout） | **有解法**（W-A/A′/A″） |
| **B2** | **写尾巴长**：请求返回 ≠ 落盘完成；每笔中位 **4613 ms**、max 8872 ms；单请求 1–19 笔 | `accept_to_durable_ms` n=86 统计 | **有解法**（W-C 少写 + W-B1 解串行） |
| **B3** | **写路径实际串行**：备菜线程 **49.7%** 时间在等上一笔 actor；唯一 actor；在途仅 **2** 笔 | §7.2（`prep_exec` 2213 ms/检查点）＋ `kPipelineDepth=2` | **有解法**（W-B1） |
| **B4** | **单写者吞吐低**：每笔写 185.3 MiB / 1062 ms ⇒ **~183 MB/s**；盘能力 2.5 GB/s、写时利用率仅 **1.9–3.7%**；每笔 **23 次 fsync** | §13.1（`object_write_ms`、`data_sync` 1924/84） | **有解法**（W-B1：提高在途 + 合并 fsync；再评估一对象一文件） |
| **B5** | **写量超设计上限**：写盘需求 ≈**267 MB/s** ＞ 单写者上限 ≈**203 MB/s** | PLAN-v3 §0（已记入 `EXPERIENCE.md`） | **有解法**（W-C 少写） |
| **B6** | **检查点粒度粗**：实际 **2048 token/检查点**，`--prefix_cache_checkpoint_interval 256` **无效** ⇒ 长请求笔数多 | `SESSION-LEDGER §11.2`（`enqueue` 58 条全为 2048 倍数） | **待查明**（A1 粒度机制未取得） |
| **B7** | **内存优先遮挡 SSD**：内存有就跳过 SSD（`not_needed/memory_prefix_available`），但**等待照付**；SSD 只在内存没有时才上 | 本次 `lookup:` 原文（8 条 `not_needed`、4 条 `hit`） | **有解法**（B1 的收窄/异步化可解） |

### 三、资源占用问题（用户质询后定性为"必须治"）

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **C1** | **写盘时吃满 4 核并与推理抢 CPU**（36 核里推理自己要用 27） | 写盘窗口 CPU **440–450%**，同窗口 GPU 0% | **有解法**（治 B3/B4 + 单独量并发吞吐） |
| **C2** | **服务空闲也烧 4 核**（本次 **409–412%**） | `EXPERIENCE.md`（2026-09-26 只排除 CUDA graph）；本次实测 | **未查明**（须线程级采样定位，§15.5） |
| **C3** | **C2 可能污染本次测量** ⇒ 4613 ms **可能偏大** | §15.4（无法区分"写盘占用"与"空转占用"） | **结论边界**（须先清空转再定干净基线） |

### 四、验收门槛 / 口径问题

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **E1** | **门②（可持续）在 256K 规模实测 FAIL**：`p99=11.18 s > 10 s` 线、`p50=2.09 s` —— 属**产品本体**问题 | `SESSION-LEDGER §15.2/§15.3`（t2-256k-a1） | **有解法**（同 B3/B4） |
| **E2** | **门③ 口径未收口**：用户已放宽到 95%，但**代码与合同仍是 99%**（驱动 `HIT_RATIO_MIN=0.99`、合同 `:10`） | `LIMITS.md:9`＋本轮实测复核 | **待拍板**（批准后一次性改） |
| **E3** | **门④ 两层判据结构性不可判**：文档一处写"下限 n≥300 ⇒ 不可判"，另一处写"300 不适用" | `SESSION-LEDGER §12.3` vs `§13.1` | **待拍板** |
| **E4** | **门⑦ 首启是空检查**（`checkpoints=0`，合同明文不得判 PASS），真实覆盖要重启阶段取 | `ONE-RUN-CONTRACT §1⑦`；本次 `SELFCHECK-COVERAGE: checkpoints=0` | **结构性**（须重启或官方链） |
| **E5** | **`prerequisites_all_pass=false`**：CPU 套件 5/6（`disk_prefix_cache_test` rc=134 属既有失败） | `SESSION-LEDGER §2` | **待拍板**（是否接受） |
| **E6** | **门③ 在 T1/小规模结构性不可达**（2048 粒度下 A-1 需 N≥204700） | `SESSION-LEDGER §11.2` | **结构性**（须 T2 口径） |

### 五、监控与可观测性问题

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **D1** | **逐请求命中统计拿不到**（手测模式无 `hit-*.json` ⇒ `requests_total` 恒 0）⇒ 无法逐条对账（客户端 253,952 vs 服务端 282,624，差 **28,672**＝14×2048 未对齐） | `hit-monitor-user-summary.json` `requests_total: 0`；runner 报告"累计 0 条请求" | **有解法**（把响应落成 `<run-dir>/hit-user-NN.json`） |
| **D2** | **客户端侧数据未采集**（用户请求原文、`usage.cached_tokens`、端到端耗时） | 本轮只能读服务端日志 | **有解法**（用户或用带落盘的调用方式） |
| **D3** | **门⑬「停服 exit code」拿不到**（服务以 `setsid` 脱离启动，无退出码可采） | 本项目起服方式 | **结构性**（须官方链记录） |
| **D4** | **两条命中打印串在冻结库里不存在**（`restore not adopted`、`Image SSD cache hit`；`strings -a` 均 0 次，源码却有）⇒ 这两项**永远采不到** | `libfastllm_tools.so` strings 复核 | **未查明**（疑与链接期裁剪有关，未验证） |
| **D5** | **代码注释陷阱**：写侧复算**实现默认开**，同文件两处注释却写"默认关闭" | `cache.cpp:83-87` vs `:987-990`/`:4106-4108` | **待修正**（改注释属改产品代码） |
| **D6** | **我的监控规则误报**：把"服务空闲"判成"疑似零进展挂起"（缺"是否有请求在途"条件） | `ALERTS.log` 620 s 告警 + 无活动连接/`enq=dur=86` | **有解法**（改规则） |
| **D7** | **本环境无 shell 审计轨迹**（AI 命令经非交互 `bash -c` 执行，不写 `~/.bash_history`）⇒ AI 行为不可追溯 | `EXPERIENCE.md`（`bash_history` mtime 停 Oct 4 14:53） | **结构性**（须自记命令+时间） |

### 六、文档与记录问题

| # | 问题 | 证据 | 状态 |
|---|---|---|---|
| **F1** | **部署命令硬伤**：提示词 §3 的 `PYTHONPATH=…/fastllm-ssd-write-core-v4/build-rewrite/tools` **该目录不存在**（真实为 `fastllm-ssd-rewrite`） | 本轮预检 `ls` 实测 | **待修正文档** |
| **F2** | **仓外资产无版本控制**（`测试/`、`EXPERIENCE.md`、`LIMITS.md`、`DATA_PROTECTION.md`、各交接单） | 项目根不在 git 内 | **部分缓解**（本轮两份新文件已在仓库内，未提交） |
| **F3** | **过时/被推翻结论仍留在记录里**（如 `EXPERIENCE:233`「写盘只是被藏」不可外推；`cached=floor(all/interval)*interval` 曾当规律） | §7.3、`EXPERIENCE:467` | **已加更正**（须持续按 R5 标注） |

### 七、不得当结论的"未取得"（如实边界）

1. 每条请求"等了多久"的精确毫秒分解（需插桩）；
2. `prep_exec` 内"等 actor"与"备菜自身工作量"的精确拆分（需 `reap_wait_ms`）；
3. `max 8872 ms` 的单笔归因；
4. A1（检查点粒度变细的机制）；
5. 空闲烧 CPU（C2）的根因；
6. D4 两条打印串为何不在库里。

---

## 17. 项目全量问题总表（本次议题 ＋ 历史遗留 ＋ 已关闭）—— 2026-10-05 汇总

> **目的**：回答"确定全部都记录了？"。此前 §16 只覆盖**本次议题**；历史遗留散落在 `AGENT_HANDOFF.md`、`SESSION-LEDGER-20261004.md`、`提示词-新窗口接手-20261005.md`、`EXPERIENCE.md` 里。本表把它们**收敛到这一处**，并**逐条核实当前状态**（避免把"已修"当"未修"、把"已裁定"当"待办"）。

### 17.1 本次议题（= §16）

**29 条编号 + 6 条"未查明/未取得" = 35 行**：
A1–A3（用户感知）／B1–B7（机制）／C1–C3（资源）／D1–D7（监控可观测）／E1–E6（验收门槛）／F1–F3（文档记录）＋第七节 6 条未取得。
**编号出现清单（可 grep 复核）**：`A1 A2 A3 B1 B2 B3 B4 B5 B6 B7 C1 C2 C3 D1 D2 D3 D4 D5 D6 D7 E1 E2 E3 E4 E5 E6 F1 F2 F3`。

### 17.2 历史遗留（**仍开放**，14 条，逐条核实过）

| # | 问题 | 来源 | 已核实状态 |
|---|---|---|---|
| **G1** | **A/B 门禁未通过**：匹配基线库 `2486388a…` **找不到**（不许拿别的库冒充） | `AGENT_HANDOFF.md:94/156/194` | **仍开放** |
| **G2** | **极端过载时"保最新"未达成**（路线 A：只靠额度扩张兜住；丢点标 `host_budget_no_victim`） | `AGENT_HANDOFF.md:383-401/415` | **仍开放**（用户已裁定路线 A，作为"未达成"如实保留） |
| **G3** | **多模态（图片）首/中/尾场景未跑** | `AGENT_HANDOFF.md:415`；`SESSION-LEDGER §16` | **仍开放**（用户裁定"以后跑"） |
| **G4** | **真断电未覆盖**（环境不可模拟） | `AGENT_HANDOFF.md:415` | **仍开放（结构性）** |
| **G5** | **256K 完整验收未跑完**（本轮实测最大 checkpoint 63,488 token；此前 `t2-256k-a1` 在 lane B 失败） | 本轮 `server.log` 的 `enqueue` 最大值；`SESSION-LEDGER §15` | **仍开放** |
| **G6** | **host 额度打到上限的极端场景未测** | `AGENT_HANDOFF.md:397/415` | **仍开放** |
| **G7** | **服务层 EIO/ENOSPC 未覆盖** | `AGENT_HANDOFF.md:416` | **仍开放** |
| **G8** | **250K 未执行** | `AGENT_HANDOFF.md:416` | **仍开放** |
| **G9** | **官方链 `run_one_session.sh` 本轮未跑**（本轮走的是手测）⇒ 门③④⑦⑬ 结构性未取 | `提示词 §10.2` | **待用户裁定**是否补跑 |
| **G10** | **仓外资产未入版本控制**（与 F2 同源） | `提示词 §10.4` | **仍开放**（本轮两份新文件已在仓库内，**未提交**） |
| **G11** | **台账 §5「未验证项」7 条**（含"门④两层判据从未真实执行""`-j36` CPU 采样从未做""历史从未跑过 interval=256 且 final<256000""MLPerf/Trap-60/vLLM 正文未读到""`v4-durable` 关键词复核不一致"等） | `SESSION-LEDGER §5`（7 条） | **部分仍开放**（详见该节） |
| **G12** | **149 MB/s 持续门禁记录不一致**：一处仍列"口径未定性"，另一处记"已裁定跳过" | `AGENT_HANDOFF.md:195` vs `§13.1`/`EXPERIENCE:318` | **记录 stale** ⇒ 以"用户裁定跳过"为准，需清理旧表述 |
| **G13** | **A/B 同源码参照库指纹不可复现**（`48389f70…` ≠ 历史 `2486388a…`）⇒ 只能作"同源码参照版" | `EXPERIENCE:320` | **仍开放（口径限制）** |
| **G14** | **"开缓存更快"仍未在 256K 规模验证**（长正短负只在 ≤60K 级验过） | `SESSION-LEDGER §17` | **仍开放** |

另：`提示词 §10` 共 **4** 条未决项，其中 2 条已并入本表（G9/G10），另 2 条为"缓存目录甲/乙"（本轮已按**甲**执行）与"`prerequisites_all_pass=false`"（= §16 的 E5）。

### 17.3 已关闭 / 已裁定"不做"（8 条，**不得当新问题重开**）

| # | 项 | 状态与来源 |
|---|---|---|
| **Z1** | 重建/压缩后 `LiveBytes=0` 记账缺陷 | **已修**（`EXPERIENCE:306`，含用例 `liveBytesSurvivesRebuildAndCompact`） |
| **Z2** | 真·两个 OS 进程争用同一 root | **已补测通过**（`EXPERIENCE:321`，用例 `twoProcessesShareRoot`）⇒ `AGENT_HANDOFF:415` 旧清单里的"真多进程"属**过时** |
| **Z3** | 同根双实例序号重复 | **已修**（`OpenShared()`，`AGENT_HANDOFF §10.2`） |
| **Z4** | shutdown drain（修1） | **用户裁定不做**（`AGENT_HANDOFF §13.2`） |
| **Z5** | v3 旧缓存 | **用户裁定"不管"**（同上） |
| **Z6** | 149 MB/s 作为**门槛** | **用户裁定跳过**（`EXPERIENCE:318`；与 G12 的旧记录不一致，**以裁定为准**） |
| **Z7** | 34 GiB 测试残留 | **用户裁定保留不删**（`AGENT_HANDOFF §13.2`） |
| **Z8** | B7（索引库确认损坏时的降级重建） | **已修并实跑 PASS**（`AGENT_HANDOFF §11.3`） |

### 17.4 计数结论（可复核）

| 类别 | 条数 |
|---|---|
| 本次议题（§16，含 6 条未查明） | **35**（29 编号 + 6 未编号） |
| 历史遗留仍开放（G1–G14） | **14** |
| **仍开放合计** | **49** |
| 已关闭/已裁定（Z1–Z8，登记以防重开） | **8** |

**边界（如实）**：本表只覆盖"**已经被记录过**"的问题；**尚未被发现的问题不在其中**（只能靠继续实测/审计发现）。**任何人若发现本表之外的已记录问题，必须追加进本表**（只追加，不删改），以保证"一处看全"。

---

## 18. A1 专项：从现有日志量出的「卡住窗口」与测量缺口（2026-10-05 02:10）

> 用户令：**先查 A1**。本节只读现有日志（`monitor-samples.log` + `hit-monitor-user.jsonl`），不重启、不占 GPU。

### 18.1 GPU 空闲窗口（采样 10 s 粒度；**已剔除"无流量"与"停服后"窗口**）

| 窗口（2026-10-05） | 时长 | CPU | 日志增长 | 缓存增长 | 判定 |
|---|---|---|---|---|---|
| 01:00:33–01:01:55 | **92 s** | 406% | +449 B | +0 MB | **有流量却 GPU 空闲**（候选卡顿） |
| 01:03:47–01:04:39 | **62 s** | 421% | +510 B | +0 MB | 同上 |
| 01:10:39–01:12:22 | **113 s** | 451% | +511 B | +0 MB | 同上（对应事件空档 455 s 的尾段） |
| 01:13:03–01:13:44 | 51 s | 443% | +8,821 B | **+901 MB** | **写盘忙碌**（等落盘的典型形态） |
| 01:17:20–01:18:53 | **103 s** | 455% | +449 B | +0 MB | **有流量却 GPU 空闲** |

**剔除项（不得当卡顿）**：00:50:03–00:56:44（411 s）＝冒烟后到用户第一条请求之间，**无流量**；01:20:46–01:32:25（709 s）包含"服务已停"，采样器已收尾（该行无字段）。

### 18.2 请求级事件空档（命中监控 1 s 粒度，锚点＝重挂监控 00:48:45）

| 空档 | 时长 | 结束时刻 |
|---|---|---|
| t=774.1 ← 656.9 | 93 s | 01:01:39 |
| t=951.3 ← 869.2 | 82 s | 01:04:36 |
| **t=1418.0 ← 951.3** | **455 s** | 01:12:22 |
| t=1666.4 ← 1600.3 | 66 s | 01:16:31 |
| t=1796.6 ← 1666.4 | 110 s | 01:18:41 |
| t=1951.8 ← 1796.6 | 134 s | 01:21:16 |

- **最强证据：455 s 空档**（01:04:36 → 01:12:22）——期间**没有任何新的前缀查询事件**，而同期采样器显示 **GPU 0%、CPU 451%**，且该窗口前段（01:13:03–01:13:44）明确是"日志+缓存都在长"的写盘形态。
- **⚠️ 口径限制**：`server.log` 里**请求到达没有时间戳**（只有 `Abort disconnected request` 这类带时间戳），所以以上是**"卡住窗口"的下界证据**，不是"每条请求等了 X 秒"的精确值。

### 18.3 三个候选原因（**现有数据无法区分**，不得挑一个当结论）

1. 请求在 **`DrainForRead`** 等落盘（发生在**请求开始前**，§7.1/§11）；
2. 请求在做**前缀快照拷贝**（48 层线性状态 ≈151 MiB/检查点，发生在**请求进行中**、CPU 侧，`EXPERIENCE §24`）；
3. **写流水线**（4 worker + 唯一 actor，CPU 440–455%）把机器拖住，间接让请求推进不动。

### 18.4 补齐测量的三个方案（**均需用户批准**）

| 方案 | 做法 | 代价 | 能得到什么 |
|---|---|---|---|
| **1（推荐）** | **受控 T1 短跑**：起服 + 2 条受控请求（1–2 分钟）；客户端记「发出/首字/结束」时间戳，同时外部 **1 s 轮询**记 `[Prefix SSD] lookup` / `[Prompt]` / `[Decode]` **首次出现** | 起服（非只读） | 直接得「**请求到达 → 开始算**」的间隔（±1 s），足以判定 A1 是否由"等待"造成 |
| 2 | **T0 store 级探针**（秒级、无 GPU）：构造"在途提交 + 新请求查询"，只量 `DrainForRead` 那一段 | 需**编译**一个探针（非只读） | 分离候选 ①（等待）与 ②/③ |
| 3 | **服务端插桩计时**：在 `Prepare` 入口 / `DrainForRead` 前后 / 快照入口打时间戳 | 需**改产品代码** | 逐段精确分解（最强，但改动最大） |

**建议顺序**：先 **1**（快速定性，代价最小）→ 若确认大头是"等待"，再 **2**（把等待单独钉死）→ 最后才考虑 **3**。

---

## 19. A1 受控短跑结果（2026-10-05 07:57–07:58，RUN=`a1-probe-1`，子代理 `1f9bb9e3` 执行）

### 19.1 结论（先看这条）

- **60–113 s 的窗口本轮未复现**：第 2 条发出时**在途写＝0**（`enqueue`=7、`v4-durable`=7、**差 0**；最后一条 durable 比 REQ2 早 **137 ms**）⇒ `DrainForRead` **无对象可等**。
- **但量到一个新的、干净的 A1 窗口 ≈7–8 s**：REQ2 发出（**07:58:07.531**）后 `restored` 在 **+7.87 s**、首个 `[Prompt] 1673 Tokens` 在 **+8.87 s**；这期间 **GPU5–8 全 0%**，直到 **07:58:15.810** 才回到 82–83%。

### 19.2 数值

| 项 | 值 |
|---|---|
| `wait1`（发出→首个 `[Prompt]`；日志口径＝**上界**） | **2.06 s**（该行在**首个 2048 分块算完**后才打印；GPU 采样显示真正开算 ≈**0.5 s**） |
| `wait2`（日志口径） | 0.36 s —— **口径失真，不得采用**（那行是 REQ1 的 `[Decode] alive=1` 残留心跳） |
| **`wait2`（真实）** | `restored` **+7.87 s**；首个 `[Prompt]` **+8.87 s**；GPU 由 0% 转忙 ≈ **7–8 s** |
| 客户端 TTFB | REQ1 **12.212 s** / REQ2 **10.832 s**（均 HTTP 200） |
| `cached_tokens` | REQ1 **0**（missed 16009，reason=prefix_mismatch）；REQ2 **14336**（rate **89.5%**，**source=memory**） |
| 等待期 GPU/CPU | GPU 5/6/7/8 **全 0%**；CPU 558%→555%（`ps -o %cpu` 是**进程生命周期均值、非瞬时** ⇒ 列为未取得项） |
| 缓存增长 | 15447→**16712 MB**（REQ1 实写 ≈1.24 GB） |

### 19.3 那 ~7.5 s 落在哪（**推断，未插桩**）

落在 `Prepare` 返回**之后**、`restored` 打印**之前**的**内存前缀恢复路径**：`qwen3_5.cpp:23230-23411` 的 queryManager / `RestorePagedPrefixCacheExtra`（`qwen3_5.cpp:10496`）＝线性注意力状态 `CopyFrom` + `ToDevice(CUDA)` + 逐层 restore；该路径含 1 ms/20 ms 级轮询 sleep（`.inc:1592/1893/2053/2136`）。
**不是** `DrainForRead` 等在途写（在途写=0 已证）。

### 19.4 未取得（不得当结论）

1. 60–113 s 窗口未复现（需"**写仍在途时**发下一条"）；
2. 7.5 s 恢复窗口的**内部构成**（禁插桩）；
3. 瞬时 CPU（未用 `pidstat`/`top -b`）；
4. `DrainForRead` 的独立耗时（全程**无 drain 日志行**）；
5. 第 1 次启动（PID 3300）的**死因**。

### 19.5 附带发现（重要，防止后续误判）

- **服务第 1 次启动（PID 3300）在 07:54:32 静默死亡**（日志停在 `Loading 39`）：`server.log` **无 Traceback/SIGTERM/OOM**、`dmesg` 无相关记录 ⇒ **"静默死亡"第 3 次**；与"父代理前台等待→工具调用被杀"**强相关（推断）**，机制未证实。
- **`[Prompt]` 的打印时机**：它在**第一个 2048 分块算完之后**才打印（自带 `Speed=`）⇒ 用"发出→首个 `[Prompt]`"衡量等待**天然高估**，**必须与 GPU 采样联合判读**。
- **`[Decode] alive=1` 心跳会残留**：拿它当"开始算"的证据会**误判**（本次 0.36 s 就是误判）。
- **复现 60–113 s 窗口的正确姿势**：**在第 1 条的写仍在途时发第 2 条**（并发，或紧随一条更长的请求）。

---

## 20. ★A1 主因已量出：命中请求的「内存前缀恢复」≈0.40 ms/token，且在模型线程上串行化（2026-10-05 08:05）

### 20.1 决定性数据（真实实测 `user-test-256k-a1`；口径＝`prefix_cache_restored` → `restored_memory` 的间隔）

| 恢复 token | 耗时 | ms/1000token |
|---|---|---|
| 10,240 | 5.0 s | 0.489 |
| 12,288 | 6.0 s | 0.489 |
| 28,672 | 12.0 s | 0.419 |
| 30,720 | 12.0 / 13.0 s | 0.391 / 0.424 |
| 34,816 | 15.0 s | 0.432 |
| 36,864 | 15.0 s | 0.407 |
| 47,104 | 20.0 s | 0.425 |
| 51,200 | 21.0 s | 0.411 |
| 59,392 | 24.0 / 25.0 s | 0.405 / 0.422 |
| 61,440 | 25.0 s | 0.408 |

- **12 个样本，中位 0.420 ms/1000 token（≈2.4K token/s）**；线性拟合：`耗时(s) ≈ 0.398 ms/1000token × token + 0.77`（吻合度极高）。
- **外推（推算，未实测）**：131,072 token → **≈53 s**；**262,144 token（满 256K）→ ≈105 s**。

### 20.2 与探针结果互相印证

- 探针 round 1：14,336 token 恢复 = **7.87 s**（0.55 ms/token，同量级）；期间 GPU5–8 **全 0%**。
- 探针 round 2（并发 A/B）：各出现 **约 7 s** 的 GPU 0% 窗口；B 的恢复把 A 的解码一起挡住，`[Decode] alive=2` 直到末尾才出现 ⇒ **模型线程上串行化**（并发只放大，不并行）。

### 20.3 这解释了 A1 的全部现象

- 真实实测里 `lookup → restored_memory` 的间隔为 5/6/12/13/15/20/21/24/25/26 s，与恢复量 10K–61K **线性吻合**。
- **103 s 的 GPU 0% 窗口 ≈ 3–4 次恢复排队**（每次 ≤26 s）⇒ 连续/并发请求会**累加**成"等好几分钟"。
- 外推 256K：**单次恢复 ≈105 s（推算）**。

### 20.4 ★对"卖点"的根本性影响（必须正视）

- 实测 prefill 速度 **1030–1736 token/s** ⇒ **0.58–0.97 ms/token**；
- 恢复 **0.40 ms/token** ⇒ **只比重算快约 2 倍**，**不是**"读盘 ≪ 重算"的量级；
- ⇒ 短请求必然亏（对应 **A2**：4K 慢 22%）；长请求也只是小幅正收益（实测 60K 快 20%）。

### 20.5 结论与优先级修正

- **A1 的主构成（本次实测）＝内存前缀恢复，不是 `DrainForRead`**；后者机制在代码里真实存在（§7.1/§11），但**两次探针都没触发**（在途写=0）。
- **修复优先级调整**：**先治"恢复路径的耗时与串行化"**，再治"写路径串行/写量"。
- **未取得**：恢复路径内部构成（探针被禁止插桩）；0.40 ms/token 的瓶颈到底是拷贝带宽、逐层/逐 chunk 调用、还是 1ms/20ms 轮询 sleep。

### 20.6 对方案（§12）的修正

- **W-A / A′ / A″（治"等待落盘"）仍然要做**（机制真实），但**不再是 A1 的第一优先**。
- **新增 W-D（恢复路径优化）**：查清并优化 `RestorePagedPrefixCacheExtra`（`qwen3_5.cpp:10496`）与 `qwen3_5.cpp:23230-23411` 的恢复流程；重点三问：
  1. 能否**批量/异步**拷回（现在疑似逐层/逐段同步）；
  2. 1 ms/20 ms 轮询 sleep（`.inc:1592/1893/2053/2136`）是否落在关键路径上；
  3. **串行化**（模型线程）能否解除。
- 先做**只读代码走查 + T0/T1 量化**（同 §18.4 纪律：禁长跑）。

---

## 21. 「能不能优化」＋ 用户令 R10（2026-10-05 08:06）

> ⚠️ **本节 §21.1/21.2 的"带宽瓶颈 / PCIe 余量"结论已被推翻，见 §22 更正。读本节必须同时读 §22。**

### 21.0 用户令 R10（常驻，已写入 `EXPERIENCE.md`）

> 用户原话："以后跑完就要退出知不知道，不要等我的通知，我已经退出了，以后不要再浪费我的电了。"

⇒ **R10**：任何实机跑/探针/起服，**在拿到目标数据那一刻（或任务结束/注定失败）立即自行收尾**——按 PID 停掉**我自有的**服务/监控/采样器，并核对"端口空 ＋ GPU5-9 归零 ＋ 无自有进程"；**不得**停下来问"要不要停服"、**不等**用户通知；汇报必须附"已收尾＋三项核对结果"。

### 21.1 结论：**能优化，而且余量极大**

- 实测：60K token 恢复用 **25 s** ⇒ 有效带宽 ≈ **85 MB/s**。
- 恢复数据量 ≈ 60K × **33.6 KB/token** ≈ **2.11 GB**（**推算**；单价来自日志 `localKVPerPage=1.05 MB`/页/卡 × 4 卡 ÷ 128 token/页）。
- 对比 PCIe 3.0 x16：**理论 12 GB/s、现实约 8 GB/s** ⇒ 当前只用到 **约 0.7%–1%**。
- **目标测算（推算）**：

| 若做到 | 60K 恢复 | 256K 恢复 |
|---|---|---|
| 1 GB/s（保守目标） | **2.11 s**（快 **12×**） | **9.0 s** |
| 8 GB/s（现实可达） | **0.26 s**（快 ~95×） | **1.1 s** |
| 12 GB/s（PCIe 理论） | 0.18 s | 0.8 s |

⇒ **这不是硬件极限，是实现层面的开销**（逐层/逐段同步调用、可能的轮询 sleep、串行化）。

### 21.2 四个优化方向（**都需先只读走查确认，再改代码**）

| # | 方向 | 参照 | 预期收益 | 风险 |
|---|---|---|---|---|
| **W-D1** | **批量/异步拷贝**：把逐层/逐 chunk 的 `ToDevice(CUDA)` 合并成大块，或用 `cudaMemcpyAsync` + 多流重叠 | TRT-LLM / vLLM 都是异步搬运 | **最大（可能十几倍）** | 中：必须保字节一致 |
| **W-D2** | **把轮询 sleep 移出关键路径**：`.inc:1592/1893/2053/2136` 的 1 ms/20 ms 轮询若在恢复路径上 ⇒ 改事件/条件变量 | 源码 | 中 | 低 |
| **W-D3** | **解除串行化**：恢复与解码/其它请求重叠（reader 线程 / 请求 park / prefetch） | TRT-LLM reader 线程；vLLM prefetch | 大（并发场景） | 中高 |
| **W-D4** | **减少恢复量**：按需恢复（先恢复能覆盖的最长检查点；线性状态与 KV 分开调度） | LMCache chunk 粒度；SGLang 页大小权衡 | 中 | 中：影响命中粒度 |

### 21.3 纪律

1. 先做**只读代码走查**（不占 GPU、不改代码）→ 出"改动清单＋回退路径＋T0/T1 验证方案"→ **用户批准后**才动代码；
2. **每次跑完立即自行收尾**（R10），汇报附三项核对；
3. 恢复路径是**缓存命中收益的核心路径** ⇒ 任何改动都必须过**字节级一致性**验证（用户红线）。

---

## 22. ★更正 §21（用户质询"你确定?数据靠谱吗?"后的自审计，2026-10-05 08:20）

### 22.1 撤回：§21 的「带宽瓶颈 / PCIe 余量」结论**不成立**

服务端**自带埋点** `[Prefix SSD] import-profile`（打点位置 `.inc:3052`，**只覆盖 SSD import 路径**）4 条实测：

| `load_ms` | `state_ms` | `kv_ms` | `copy_ms` | `total_ms` |
|---|---|---|---|---|
| 6193.3 | 80.3 | 512.3 | **3.8** | 6789.7 |
| 10882.8 | 82.7 | 976.7 | **3.5** | 11945.7 |
| 4024.4 | 82.5 | 346.8 | **3.6** | 4457.3 |
| 17122.4 | 81.2 | 1497.1 | **3.4** | 18704.0 |

- **`load_ms` 占 90–92%**（定义见 `EXPERIENCE:64`：SQLite 查询 + state JSON 解析）；
- `kv_ms` 占 8–12%；`state_ms` <2%；
- **`copy_ms` 只有 3.4–3.8 毫秒**（拷回显卡几乎免费）——把它当成瓶颈是**归因错误**。

⇒ 因此以下说法**全部撤回**：「有效带宽 85 MB/s」「只用了 PCIe 的 1%」「提高拷贝速度可快 12–95 倍」。
⇒ **修正后的优化靶子＝`load_ms`（元数据 / SQLite / state JSON 解析）**。这与既有记录**第三次指向同一处**：`EXPERIENCE:64`（"约 960 ms 花在逐 bundle 遍历 state JSON 构造读请求"）、2026-09-27 的 prep≈1300 ms 记录——**这次有服务端自己的计时支撑**。

### 22.2 我的时长数据精度审计（如实标注，不粉饰）

- 12 个 `prefix_cache_restored → restored_memory` 间隔：5.008 / 6.010 / 12.017 / 12.019 / 13.020 / 15.021 / 15.024 / 20.031 / 21.032 / 24.035 / 25.037 / 25.039 s
  ⇒ **全部落在"整秒 + 0.01~0.04"** ⇒ 被 **1 秒轮询量化**，真值有 **±1~2 s** 不确定度。
- ⇒ "**0.40 ms/token**" 是**对量化数据的拟合**：**方向可信、精度被夸大**；§20 的表格/拟合应读作"≈0.4 ms/token（±），粗粒度"。
- **配对有效性审计（本次通过）**：12/12 组的两个事件 **token 数完全一致**；且真实实测全程 **`[Decode] alive = 2` 出现 0 次**（无并发）⇒ 跨请求错配可能性低。

### 22.3 仍未取得（不得当结论）

1. **内存恢复路径（12 次）没有任何埋点** ⇒ 那 5–25 s 的**内部构成未取得**；把它归因为"内存恢复耗时"是**推断**（依据：`restored_memory` 紧随其后 + GPU 0%），**不是分解实测**；
2. `load_ms` 的内部构成（SQLite 查询 vs JSON 解析各占多少）未取得；
3. 瞬时 CPU 未取得（`ps -o %cpu` 是进程生命周期均值，不可用）。

### 22.4 数据可信度清单（后续引用必须区分）

| 数据 | 可信度 | 理由 |
|---|---|---|
| 服务端自带计时：`accept_to_durable_ms`、`import-profile`（load/state/kv/copy_ms）、`v4-store-cum` 分段 | **高** | 服务进程自己计时 |
| 命中数据：`CACHE-HIT`、`cached_tokens`、`restored: tokens=` | **高** | 日志/响应字段 |
| 源码事实：`DrainForRead`、`kPipelineDepth=2`、唯一 actor、`write workers=4`、写侧复算默认开 | **高** | 可直接查行号 |
| GPU 空闲窗口（采样器 1–10 s） | **中** | 只能证明"GPU 空闲了 N 秒"，**不能证明原因** |
| 我的"事件间隔"（轮询 jsonl） | **中低** | ±1~2 s 量化；顺序可信、精度差 |
| 我推算的字节量/带宽（33.6 KB/token、2.11 GB、85 MB/s） | **低** | 口径不确定；且已证明拷回仅 3.5 ms ⇒ 与瓶颈无关 |

### 22.5 要拿到可信数字的两条路（均需用户批准）

- **A（推荐，只读）**：只读代码走查 `load_ms` 的实现（`.inc:2790-3052` 一带 + Import 的 SQLite/JSON 路径），先查清"解析了什么、多少次、每次多久"——**不占 GPU、不改代码**；
- **B（最彻底，改代码）**：给**内存恢复路径**加与 `import-profile` 同款的分段计时（插桩），再 T1 短跑取数；**跑完立即收尾**（R10）。

### 22.6 用户令补充（本次质询产生）

- 用户质询"**你确定?数据靠谱吗?**"⇒ 本条确立：**引用任何数字前必须标注"来源＋可信度"**；**自己的外部观测（轮询/采样）不得与"服务端自带计时"混为一谈**；**推断必须显式标注，且不得写进"结论"抬头**。

---

## 23. 「那 5–25 秒」：已确定的部分 与 必须插桩才能确定的部分（2026-10-05 08:35）

### 23.1 已确定（源码可逐行核对，不需要运行）

1. **两行打印之间只有这一段代码**：
   `qwen3_5.cpp:23398-23405`
   ```cpp
   for (int layer = 0; layer < model->block_cnt; layer++) {          // 64 层
       auto keyRefs   = model->GetPagedKVCacheManagers(layer, true);
       auto valueRefs = model->GetPagedKVCacheManagers(layer, false);
       if (!restorePagedCache(ctx->pastKeyValues[layer].first,  keyRefs) ||
           !restorePagedCache(ctx->pastKeyValues[layer].second, valueRefs)) return -1;
   }
   ```
   前一行打印在 `qwen3_5.cpp:10594`（`RestorePagedPrefixCacheExtra` 尾部），后一行打印在 `.inc:1470`（`OnPersistentPrefixRestored`→`Restored`）。
2. 循环内被调用的东西只有：`GetPagedKVCacheManagers`、`queryManager`（**带 `queriedPages` 缓存**，每个 manager 只 `Query` 一次）、`restoreOne`（`manager->Pick` + `Data::Resize` + `pageIndex.assign`）、`UpdateUnitSize`。
3. **`Data::Resize` 只改元数据，不分配、不清零**（`fastllm.cpp:1927-1987`；全函数无 `resize/malloc/memset/assign` 之类的缓冲操作）⇒ **排除"按 cachedLen 分配/清零"**。
4. **`PagedCacheManager::Pick` 是轻量**（`fastllm.cpp:6033-6061`）：对每个 page 做 `pageRefCount++` 与 set 擦除；必要时对 `freePages`/`triePages` 做一次 **O(总页数≈6437)** 的压缩。

⇒ **静态阅读找不到能吃掉数秒的语句。** 此前"`Resize(cachedLen)` 与实测线性吻合"只是**形式上的巧合**（它并不分配）。

### 23.2 结论（把"确定"与"不确定"分开）

- **确定**：那 5–25 s **100% 落在这段恢复循环（`23398-23405`）之内**（因为两行打印之间只有它）。
- **确定为排除项**：拷回显卡慢 ⟶ **排除**（SSD 路径实测 `copy_ms=3.4–3.8 ms`）；按 cachedLen 分配/清零 ⟶ **排除**（`Resize` 不分配）。
- **尚未确定**：**具体是哪一个调用、各占多少毫秒**。静态阅读**无法**得出（所有候选项静态看都很轻）⇒ 说明耗时**很可能是"阻塞/等锁/同步"性质，而不是纯 CPU 计算**（这一点也**只是推断**）。
- ⇒ **要给出确定的分解，唯一可靠办法＝在那段循环内插桩计时。**

### 23.3 请求批准：在恢复循环内插桩（只加计时，不改语义）

- **改动范围**：仅 `qwen3_5.cpp:23398-23405` 循环内，累计各类调用的耗时（`GetPagedKVCacheManagers` / `queryManager` / `Pick` / `Resize+assign` / `UpdateUnitSize`），循环结束**打印一行**（形如 `restore-profile: gather=… query=… pick=… assign=… total=…`）；
- **不改语义、不加锁、不动数据路径**；建议加 env 开关（默认关），跑时打开；
- **回退路径**：单文件改动 + 未提交 ⇒ `git checkout -- src/models/qwen3_5.cpp` 即回退；有 env 开关则关掉即恢复行为；
- **验证**：T1 一次（1–2 分钟，一条 16K/32K 请求即可触发内存恢复路径）⇒ 拿到逐段毫秒数；**跑完立即自行收尾**（R10：停服并核对端口空/显存归零/无自有进程）；
- **风险**：埋点只读计时；缓存字节一致性不受影响（不碰数据与校验）。

---

## 24. 100% 确定的汇报（2026-10-05 08:45；用户令"我要的是 100% 确定的汇报"）

> **判定标准（本清单为什么可称"100% 确定"）**：只收三类——
> ① **服务进程自己的计时/日志原文**；② **源码行号**；③ **本人或子代理的观测（并标注精度）**。
> **任何推断、未取得、无法复核的数字一律不进本清单**（它们集中在 §23/§5「未取得」）。
>
> ⚠️ **本节已被 §25 自审计更正（2026-10-05 09:00）：#9 口径错、#2/#3/#8 需加限定。以 §25.4 为准。**

### 24.1 服务端自带计时（可信度最高）

| # | 事实 | 原文/来源 |
|---|---|---|
| 1 | **KV 池 823,936 token**（totalPages=6437, pageLen=128）；**单会话窗口 262,144 token** | `user-test-256k-a1/server.log`：`KV Cache Token limit: 823936 tokens (totalPages=6437, pageLen=128)`、`Model context window: 262144 tokens per session` |
| 2 | **落盘单价 `accept_to_durable_ms`：n=86，中位 4613 ms，p90 7582 ms，最大 8872 ms** | 同日志，服务进程自打印 |
| 3 | **SSD 恢复路径分段（4 条 `import-profile` 全量）**：见下表 | 同日志 |
| 4 | **写 worker = 4** | 同日志：`write workers = 4` |

`import-profile`（服务端自测，单位 ms）：

| load_ms | state_ms | kv_ms | **copy_ms** | total_ms |
|---|---|---|---|---|
| 6193.3 | 80.3 | 512.3 | **3.8** | 6789.7 |
| 10882.8 | 82.7 | 976.7 | **3.5** | 11945.7 |
| 4024.4 | 82.5 | 346.8 | **3.6** | 4457.3 |
| 17122.4 | 81.2 | 1497.1 | **3.4** | 18704.0 |

⇒ **`load_ms` 占 90–92%**；**`copy_ms` ≤ 3.8 ms**（这一条**确定**）。

### 24.2 源码事实（行号可逐行核对）

| # | 事实 | 行号 |
|---|---|---|
| 5 | 读侧存在**无超时等待**：`DrainForRead()` → `ReapPending` → `done.wait(...)`；且位于内存命中判断**之前** | `disk_prefix_cache.cpp:4782`／`:3457`／`:2770`／`:2686`（`wait` 无 timeout）；`.inc:2683` 先于内存判断 |
| 6 | 流水线深度 **2**；写者**唯一**（"绝不增加 store writer"） | `disk_prefix_cache.cpp:2543`；`.inc:452-453` |
| 7 | 写侧复算**实现默认开**，而同文件注释写"默认关闭"（注释与实现不一致） | 实现 `disk_prefix_cache.cpp:83-87`；注释 `:987-990`、`:4106-4108` |
| 8 | 命中后两行打印之间**只有**逐层恢复循环；`Data::Resize` **不分配数据缓冲**（唯一 `resize` 是 `strides.resize(dims.size(),1)`，≤4 元素） | `qwen3_5.cpp:23398-23405`；`fastllm.cpp:1927-1987` |

### 24.3 观测（精度已标注，勿当精确值用）

| # | 观测 | 精度 |
|---|---|---|
| 9 | **服务空闲时 CPU 中位 434%（范围 358–455%）**（207 个样本，期间无请求） | 采样器 10 s/次 |
| 10 | 12 组"内存恢复"两行日志的写入间隔：5.008 / 6.010 / 12.017 / 12.019 / 13.020 / 15.021 / 15.024 / 20.031 / 21.032 / 24.035 / 25.037 / 25.039 s | **1 秒轮询 ⇒ ±2 s**；12/12 组 token 数一致；全场 `alive=2`=0（无并发） |
| 11 | 探针 round 1：REQ2 **cached_tokens=14336（89.5%）**；`restored` 距发出 **7.870 s**；首个 `[Prompt]` **8.87 s**；在途写（`enqueue − v4-durable`）**= 0** | 0.5 s watcher + 客户端时间戳 |
| 12 | 服务死亡事件 3 次：00:13:43（ERR-8，无痕迹）、01:32（**用户手动停**）、07:54:32（无 Traceback/SIGTERM/OOM） | 日志/进程核对 |

### 24.4 明确排除（曾被怀疑，已证否）

| 曾被怀疑 | 结论 | 依据 |
|---|---|---|
| 拷回显卡慢 / 带宽瓶颈 | **排除** | `copy_ms ≤ 3.8 ms`（#3） |
| 按 cachedLen 分配/清零慢 | **排除** | `Resize` 不分配数据缓冲（#8） |
| 请求被"在途写"拖住（探针两轮） | **未发生** | 在途写 = 0（#11、§19） |

### 24.5 本清单**不含**（故不声称确定）

1. 那段恢复循环**内部各调用各占多少毫秒**（静态看都轻，需插桩）；
2. **空闲烧 CPU 的根因**（只有观测值，无归因）；
3. 写路径 4.6 s 的**完整**分解（仅有子代理 S4 的分段，`prep_exec` 内部未拆）；
4. A2"短请求更慢"的逐项归因；
5. 服务静默死亡（07:54:32）的**根因**。

### 24.6 唯一能让 24.5 变确定的办法

在 `qwen3_5.cpp:23398-23405` 循环内**插桩计时**（见 §23.3：只加计时、env 开关、单文件可 `git checkout` 回退）→ T1 一次 **1–2 分钟** → **跑完立即自行收尾**（R10）。**需用户批准。**

---

## 25. 对 §24「100% 确定清单」的自审计与更正（2026-10-05 09:00；用户问"确定这些数据可行?"）

### 25.1 我自己发现的**错误**（必须改）

- **§24 #9「空闲 CPU」口径用错了**：434% 是**全部 207 拍**的中位数（**含请求处理期**），不是"空闲时"。
  **更正（按"日志零增长"筛选，98 拍）**：**中位 429%，范围 387–454%**；有活动的 108 拍中位 **440%**。
  ⇒ 结论（空闲时确实烧 ~430%）不变，但**数字与口径以更正后为准**。

### 25.2 我独立复核了探针数据（不再二手转述子代理）

直接读原始文件 `a1-probe-1/timeline.log` 与 `client-timeline.jsonl`（毫秒时间戳）：

| 事件（round 1 · REQ2） | 时刻 | 相对发出 |
|---|---|---|
| 客户端发出（客户端自记） | 07:58:07.531 | 0 |
| 它自己的 `lookup`＋`CACHE-MISS`（`memory_prefix_available`，14336） | 07:58:07.895 | **+0.364 s** |
| `[PrefixCache] restored: tokens=14336 source=memory` | 07:58:15.401 | **+7.506 s** |
| `[PrefixCache] hit`（命中率 89.5%） | 07:58:15.401 | +7.506 s |
| 首个 `[Prompt] 1673 Tokens` | 07:58:16.402 | **+8.871 s** |

**同一前缀（14336 token）内存恢复，三次实测**：round1 = **7.506 s**、round2·A = **7.006 s**、round2·B = **7.006 s**
⇒ **≈7.0 s，重复性很好** ≡ **≈0.49 ms/token**（与 §20 的 0.42 ms/token **独立吻合**）。
⇒ **并且**：round2 里 B 的 `lookup` 出现在 A 的 `restored` **之后 0.5 s**（08:01:31.058 → 08:01:32.560）⇒ **B 连"前缀查询"都被 A 的恢复挡住** ⇒ **恢复在模型线程上串行化**（原始时间线直接支持）。

### 25.3 §24 中需要**降级/加限定**的条目

| §24 条目 | 问题 | 处置 |
|---|---|---|
| #2 `accept_to_durable_ms` | 同一台机当时**空转烧 4 核**，数字**可能被抬高**；且**单次运行、单一配置** | 加限定 |
| #3 `import-profile` | **只有 4 个样本**；**只覆盖 SSD 路径**；内存恢复路径（12 次）**无埋点** ⇒ 不可外推；`load_ms` 的**定义**引自 `EXPERIENCE:64`，本轮**未重新逐行核对** | 加限定（结论仅限那 4 次 SSD 恢复） |
| #8 "两行打印之间只有那段循环" | 真实区间是 `qwen3_5.cpp:23295-23410`（**循环＋lambda 定义＋`currentTokens.erase`**）；且 `UpdateUnitSize()` **函数体未读** | 改准确表述 |
| #9 空闲 CPU | 口径错 | **更正**（见 25.1） |
| 全部 | **单次运行/单一配置**（§3 那条命令、5 卡、该缓存目录） | 加"不代表生产配置" |

### 25.4 更正后仍然 **100% 确定**（精简版，引用请以此为准）

1. KV 池 **823,936 token** / 单会话窗口 **262,144 token**（**该配置下**）；
2. `accept_to_durable_ms`：n=86，中位 **4613 ms** / p90 **7582** / max **8872**（**该次运行**）；
3. SSD 恢复 **4 次**：`load_ms` 占 **90–92%**、**`copy_ms` ≤ 3.8 ms**（**仅这 4 次**）；
4. **`write workers = 4`**；
5. 读侧**无超时等待链**（`disk_prefix_cache.cpp:4782/3457/2770/2686`，无 timeout；`.inc:2683` 在内存判断前）；
6. `kPipelineDepth = 2`；写者**唯一**（`disk_prefix_cache.cpp:2543`；`.inc:452-453`）；
7. 写侧复算**实现默认开**、注释写"默认关闭"（`:83-87` vs `:987-990`/`:4106-4108`）；
8. ★**同前缀（14336 token）内存恢复 ≈7.0 s，三次实测 7.506 / 7.006 / 7.006 s**；其间 GPU 0%；**并发时被串行化**（原始时间线）；
9. 空闲时 CPU **≈429%**（n=98，"日志零增长"口径，387–454%）；
10. 07:54:32 服务**静默死亡**（无 Traceback / 无 SIGTERM / 无 OOM）。

### 25.5 仍然**不确定**（故不在 25.4）

1. 那 **7.0 s 的内部构成**（循环内各调用各占多少）——静态读不出，**需插桩**；
2. `load_ms` 的**定义与内部构成**；
3. **空闲烧 CPU 的根因**；
4. 写路径 4.6 s 的**完整**分解；
5. 上述数字能否代表**生产配置**（未在生产配置下复测）。

---

## 26. 方案前提只读核对结果（2026-10-05 09:20，子代理 `dc5383e4`；**这一步就是 ERR:454 要求的 R1 核对**）

### 26.1 五条前提逐条判定

| 前提 | 判定 | 关键证据 |
|---|---|---|
| **P-b** 恢复区内有轮询 sleep 且可达 | **不成立** | ① `qwen3_5.cpp:23236-23420`、`10496-10599` 两段 grep `sleep_for/ usleep/poll/while`（while 仅 for 循环）**无命中**；② 四处 sleep 全在**别的函数**：`Capture()` 的 parent-adopt 重试（`.inc:1592`）、pin 轮询（`.inc:1893`，且 `PinDeferOnRequestPath()` **默认 false**）、写 worker `Export()`（`.inc:2053/2136`）、v4 读对象条件重试（`disk_prefix_cache.cpp:4646`，deadline 2000 ms） |
| **P-c** 恢复可与解码/其它请求重叠 | **不成立（结构性被钉死）** | 恢复发生在**模型唯一调度线程**上、且**持全局 `dictLocker`**：`qwen3_5.cpp:23862` 加锁 → `:24112 tryRestorePrefixCache` → `:24280` 解锁；全局快照锁 `Qwen35LinearPrefixSnapshotsMutex` **从 `:10507` 持到 `:10592`**，锁内含**同步 H2D**（`ToDevice(CUDA,…,true)`，`:5224`）⇒ **可解释"恢复期间 GPU 0%"**；同一把锁还被前缀查找/快照登记/Import 发布/Erase 使用 ⇒ **恢复会挡住所有其它请求** |
| **P-d** 可以减少恢复量 | **不成立** | 页已按 `minCachedPages` 截断后才 `Pick`（`qwen3_5.cpp:23351-23356`），不存在"恢复了用不到"；且 `QueryPagedPrefixCacheExtra` 返回 0 时**直接不恢复**（`:23313-23319`）⇒ 该方向空间≈0 |
| **P-e** 合并重复逐层调用能省时间 | **部分成立，但只值 ms** | `GetPagedKVCacheManagers` **257** 次、`manager->Query` 前缀被**全量查两遍**（`persistent.inc:2669-2676` 与 `qwen3_5.cpp:23273-23292`）、`QueryPagedPrefixCacheExtra` **2 次/请求**；与本轮实测"整段 41 ms"互证 ⇒ **够不上秒级** |
| **P-f** `Data::UpdateUnitSize()` 成本 | **成立（O(1)）** | 定义 `fastllm.cpp:1848-1925`；KV 用的 `FP8_E4M3`/`FLOAT16` 走 `:1865/:1860` 分支，末尾只做 O(1) 赋值 |

### 26.2 ★两条"会改变方向 / 会害人"的发现

1. **注释与代码矛盾（门槛默认值）**：`.inc:187` 实现为 `if (text == nullptr) return 0;`（**默认 0＝不设门槛**），而同文件 `:177/:204` 注释写"默认 16384" ⇒ **任何"14336 token 会被门槛挡掉"的假设都不成立**。此坑必须记录（与写侧复算"注释说默认关、实现默认开"同类）。
2. **第一轮插桩的盲区（已澄清）**：`RestorePagedPrefixCacheExtra` 未单独计时、被并进 `phaseB`；但 `total(begin→end)=41 ms` **已包含它** ⇒ **那 7 s 不在其中**，仍在 `end → restored`（即 `Restored()`）之间 ⇒ **第二轮插桩方向正确**。

### 26.3 由此对既有方案的更正（**本节生效**）

| 既有条目 | 更正 |
|---|---|
| §23.3 / §24 把 `.inc:1592/1893/2053/2136` 当作"恢复路径上的轮询 sleep" | **更正：不在恢复路径上**（P-b） |
| §12 **W-D4 减少恢复量** | **基本作废**（P-d） |
| §12 "合并重复逐层调用" | **上限仅 ms**（P-e ＋ 实测 41 ms） |
| §12 **W-D3 解除串行化** | **确认是真问题**，障碍已定位：`dictLocker` ＋ 全局快照锁 ＋ 锁内同步 H2D（P-c） |
| §12 **W-D1 批量/异步拷贝** | 仍**作废**（`copy_ms ≤3.8 ms`） |

---

## 27. 三份只读核对结果的落盘（2026-10-05，用户批准「把第 7、8、9 项补落盘」）

> 背景：子代理 `36438d49` / `e60e6869` / `050ff921` 的报告此前**只存在于对话中**，未落盘 —— 违反用户常驻令「所有有效数据必须落盘」与 `EXPERIENCE.md:459`（同类错误上一任 AI 犯过）。本节补齐。
> 标注约定：**已验证** = 子代理实际读到该行/该值；**推断** = 由已读代码/数据静态推理。

### 27.1 子代理 `36438d49`：Load 接口调用方与改动面（已验证）

**两个 public 重载 + 一个 private 实现体**
- `include/utils/disk_prefix_cache.h:202-203` 旧重载 `Load(key, std::string &identity, std::vector<std::string> &objectBytes, error)`
- `:208-209` 新重载 `Load(key, const std::string &expectedIdentity, …)`
- `:358-361`（private）`LoadWithIdentity(key, expectedIdentity, outIdentity, objectBytes, error)`
- 实现：`:4562-4567`（旧→委托）、`:4569-4573`（新→委托）、`:4575-4685`（实体，`DrainForRead` 在 `:4580`）

**★ 重载选择陷阱（推断，C++ 引用绑定规则）**：第 2 参 `std::string&` vs `const std::string&`，传**非 const 左值**时选**旧重载（不过滤 identity）**。⇒ `test_disk_prefix_hostlimit.cpp` 6 处 + `test_disk_prefix_store_v4.cpp` 66 处 + 探针 3 处**绝大多数走旧重载**；生产唯一确定走新重载的是 `:1856`（`const auto id`）。**只改一个重载会让同一行代码静默换重载** ⇒ 必须成对新增、旧重载保留为薄包装。

**`ReadSession::Load` 的调用方（生产 3 处，全在 `qwen3_5_persistent.inc`）**
1. `:1413` `LoadImage` → **imageStore**（v4 扁平 ObjectList 路径），消费 `state["count"]`/`state["chunks"]`
2. `:1572` `adoptFrom`（父检查点采用），消费 `parent["kv"]`（`:1581`）
3. `:2798` `Import`（lookup 命中热路径），消费 `state["kv"]`（`:2885`）
   测试：v3 `test_disk_prefix_cache.cpp:36,202,273,456,569,592,621,649`；v4 `test_disk_prefix_store_v4.cpp:357,385,394,554,1195,1217,1507,1562,3012,3170`

**★ `ObjectEntry` 已带 hash（对 W-1 是零成本）**
- `include/utils/disk_prefix_format_v4.h:134-139`：`struct ObjectEntry { uint32_t kind; uint64_t bytes; uint64_t offset; std::string hash; };`
- `disk_prefix_format_v4.cpp:262-298`（`:285 value.hash.assign(entry+24, 64)`）；`DecodeObjectBatchPayload:550-567` 直接调用它，`entries` 全填好
- `ObjectBytes:3602-3626` 本就用查询哈希校验（`:3620 if (Digest(body) != hash)`）⇒ 哈希现成，不必改格式层

**`state["kv"]` 的合成点与消费点**
- 合成点唯一：`disk_prefix_cache.cpp:1876-1906`（`if` 起于 `:1879`；`ChainBlocks` 在 `:1882`；块对象 `Json::parse` 在 `:1892`；`ParseBlockRow` 在 `:1897`；`kv.push_back` 在 `:1901`；`fields["kv"]=Json(kv)` 在 `:1903-1905`）
- 写侧产生紧凑形态：`:3093-3116`（`BuildBlockChain`）；`SplitBlocks:495` + `:506` 保证 bundle **不跨 256-token 块** ⇒ 「按链顺序展开」与「按 begin 排序展开」等价
- 真消费点（生产 2 处）：`:1581-1584`（`state->kv` 承载继承清单、缩减 `reservation`）、`:2885-2941`（`Import` 组 `bundlesByBegin` → `ReadMany`）
- 测试断言 2 处：`test_disk_prefix_store_v4.cpp:3013-3026`、`:3171`
- **`sha256` 链路只依赖 `state->v4Objects`（`ReadMany` v4 分支 `:1918-1945` 纯内存）⇒ 与 kv 是否合成无关**

**★ 会改变改动面的四条（均已验证）**
1. **`ChainBlocks` 每个 Load 被调用两次**：`LoadWithIdentity:4658` 一次、`ReadSession::Load:1882` 再一次
2. **块对象被 JSON 解析两次、`ParseBlockRow` 跑两次**：`:4668/:4670` 与 `:1892/:1897`（`ParseBlockRow:626` 内含 `BlockContentDigest` ⇒ 每块两次 SHA）
3. **`state->allowed`（`:1907-1908`）在 v4 下是死代码**：只在 v3 分支 `:1959-1960` 被读，v4 在 `:1945` 提前 `return` ⇒ `CollectRefs` 对整棵合成 kv 的遍历纯浪费
4. **`ObjectBytes` 每次把整条记录 region 拷贝两遍**：`DecodeObjectBatchPayload:565 payload.assign(...)` 拷整个 region，`:3619 region.substr(...)` 再拷目标对象 ⇒ 同记录内取 k 个对象则 region 被拷 k 次

**读侧无批量设施；写侧有可照抄的 IN 批查**
- 批量 SQL `WHERE hash IN (?,…)` 500/批，**3 处内联、全在写路径**：`:4164-4173`、`:4279-4292`、`:4406-4423`
- `V4ReadRecordCached:2410-2431` 是**单槽** thread_local 缓存（`:2380-2387`），跨记录交替取对象会 thrash
- `blocks` 表只有 `chain_key` 主键 + `object_hash` 索引（`:3510-3514`），**无 (identity,key) 索引**；`objects.hash TEXT PRIMARY KEY`（`:3486`）
- 无 `ObjectBytesMany` / `ReadMany(hash 列表)`（Impl 成员 `2434-3866` 内唯一读 helper 就是 `ObjectBytes`）

**风险清单（9 条，摘要）**：①公共 API 断裂面 75 处；②hostlimit 夹具 `:208-221` 依赖 identity 出参 + 逐条 `Digest`，旧重载不可删；③重载串味；④v3 路径无 `DiskPrefixV4Store::Load`（走 `:1911 LoadRecord`），只改 v4 块即安全；⑤格式层签名不应改；⑥`ObjectBytes` 其它调用方（`:5625,5660,5691,5762,6027,6064,6122`）只要 bytes ⇒ 用新增出参而非改签名；⑦Python 审计 `evidence/tools/ssd_audit_cache_v4.py:14,411,751` 按产品语义离线复算，只要不动盘上格式就不受影响；⑧`v4Objects` 去重语义现为 `map[Digest(bytes)]=bytes`，改对写须依赖 `:4631 fetched`；⑨错误串（`missing_cache_record`/`v4_block_missing` 等）是测试与看门狗依赖的契约，不可改

### 27.2 子代理 `e60e6869`：Load 成本量级与收益上限（已验证，只读 SQL + 记录头校验）

**descriptor 真值**：`length=14336`、`block_count=56`、`block_tokens=256`、`chained_tokens=14336`、`dtype=fp8_e4m3`、`chain_tip=cf67709e…fd652b`、`state=563d2272…2088e`；`roots` 行 `seq=2416`、`bytes=188842306`、`live=1`

**★ `blocks` 表的计数陷阱（会让核算全错）**：`blocks` 以 `chain_key` 为唯一键，`key` 列只是写入时的检查点 key。**本 key 只登记 8 行（block_index 48–55），其余 48 行属父检查点 `key=36f96840…`** ⇒ 必须从 `chain_tip` 沿 `parent` 走满 **56 跳**才拿到全链；按 `blocks.key` 直接 count 会得到错误的 8。

**对象账**：唯一对象 **520 个** = 1 state + 56 block + 463 KV 分片；`CollectRefs(state)`=15（`linear_chunks` 10 + `speculative_chunks` 5）；56 块 × 8 个/块 = 448
**字节**：min 14,226 / 中位 1,048,576 / max 8,388,608 / 均值 1,141,704 / **合计 593,686,144 B（566.2 MiB）**
　分类：`state(kind4)` 1 个 14,226 B；`block(kind5)` 56 个共 2,557,678 B（45,103–45,878）；`kv 分片(kind1)` 463 个共 591,114,240 B（1 MiB×448 + 8 MiB 级 15）
**记录**：`objects.offset` = OBJECT_BATCH 记录起点；**82 条不同记录**、payload 合计 635,936,768 B（606.5 MiB）；平均记录 7.52 MB

**★ 单槽缓存下的读放大模拟（本次 T0 实测已证实）**：按 Load 真实顺序 + 单槽缓存 ⇒ **记录读 467 次、实读 3,513,020,416 B = 3350.3 MiB、放大 5.92×**（读 1 次 18 条 / 2 次 1 条 / 5 次 3 条 / 6 次 11 条 / 7 次 26 条 / 8 次 23 条）；理想上界 = 82 次 / 606.5 MiB。
　→ 2026-10-05 T0 实测值：`rchar=3,513,920,096 B`（3351.1 MiB）、放大 **5.919×**（见 `T0-LOAD-SPLIT-MEASURED-20261005.md`）

**收益上限算术（实算）**
| 方向 | 结果 |
|---|---|
| 每对象一次 SQLite 点查 | **本机实测 4.05 µs/次 × 520 = 2.1 ms**（新 cursor 4.6 µs ⇒ 2.4 ms）⇒ **W-2 作废** |
| 每对象再算一次 SHA256（566.2 MiB @461 MiB/s） | **1.228 s**（本机 OpenSSL 实测 438.9 MiB/s ⇒ 1.29 s）→ T0 实测 1525.2 ms |
| 记录级 SHA（若覆盖整条 payload 3350.3 MiB） | 7.27 s —— **但源码事实是 OBJECT_BATCH 的 `RecordDigest` 只覆盖对象表（16+n×88 B），不覆盖 payload**（`disk_prefix_format_v4.cpp:492` + `:457-464`）⇒ 实际仅 ~1.5 MB ≈ **3 ms**，不是成本 |

**源码常量**：`kMaxObjectBytes = 8 MiB`（`include/utils/disk_prefix_format_v4.h:31`）、`kMaxPackedPayloadBytes = 16 MiB`（`:30`）
**两条口径提醒**：①`kv` 表只有 2 行、与 KV 分片无关（一行 identity 元数据、一行 `cost:identity` 的 `native_read=0.5386 ms/token`）；②`objects` 表**没有 container 列**（列只有 hash/kind/bytes/offset），记录归属只能用 `offset` 反解记录头。

### 27.3 子代理 `050ff921`：adopt 的 Load 次数与「读回来整包扔掉」（已验证）

**`adopt` 一次 Capture 里最多调用 `adoptFrom` 次数 = `3 × (1 + M) + C`**（**无上界**）
- `3`：重试循环 `.inc:1592`；每轮**无条件**先打一次同 key 的 `adoptFrom(parentKey,…)`（`.inc:1594`，**不去重** ⇒ 同一 key 可能被全量 Load 多次）
- `M`：`:1596` 那处 `ListCheckpoints("",family,cacheLen,"prefix",parentPrefix)` 中通过 3 道过滤的行数，**每轮重扫**故 ×3
- `C`：循环后 `:1613` 那处 `ListCheckpoints("",family,cacheLen,"prefix","")` 通过过滤的行数（无 prefix 过滤 ⇒ 返回该 family 全部 `kind='prefix'` 且 `length<=cacheLen` 的 live 行）；默认 `interval=1024` 时 147456 上下文下理论可达 ~143

**每次 `adoptFrom` 都是完整 `ReadSession::Load`，无任何轻量分支**（`:1568-1588`）；失败候选每次至少先烧 `pushObject` 的 **2 s** 有界重试（`disk_prefix_cache.cpp:4628/4632`）

**★ `state->inherited` 全仓从未被解引用**（`grep` 全命中仅 `:239` 声明、`:1571/:1585` 赋值、`:2018/:2542` `reset()`）；`Export` 一开头 `state.inherited.reset()`（`:2018` 注释 *The writer's shared lease now protects all refs*）⇒ **为 adopt 读回来的 566 MB 字节，只用了 `parent["kv"]` 清单与几个标量（`:1573-1581`），其余整包丢弃**

**而 `kv` 清单只需 root 状态对象 + 块对象即可合成**（`:1888-1905`；块对象只含 `sha256` 引用，`:569-579`）⇒ **`linear`/`speculative` 分片与 KV payload 对 adopt 全是无用读**

**★ W-3（轻量 `Descriptor` 预筛）不成立**
- `Descriptor:4755-4777` 只 JOIN `checkpoints`+`roots` 两张**投影表**，**不碰 `objects`、不碰 control.log** ⇒ 只能证明「live root 行在」，**证明不了对象在**
- 历史主流失败形态正是「描述符正常、Load 才失败」：`EXPERIENCE-20261004.md:371`（`v4_object_missing` → `v4_block_chunk_missing`）、`:382`（`v4_block_parent_missing`）
- descriptor 字段集 `:3134-3144` 里**没有 `layout`**，而 `adoptFrom` 要校验它（`.inc:1576`）
- `ListCheckpoints` 粒度 = **每一条 live 检查点行一条**（无 `DISTINCT`，`:4808-4816`），对照 `CheckpointLengths:4779-4798` 用了 `SELECT DISTINCT` ⇒ 同一 length 可多行
- 「descriptor 只有 563 字节」**在源码/仓库记录中无出处**（本代理按字段集构造样例实测 528 B，量级一致）

**若真要走「清单-only」，必须显式补回被丢掉的 fail-closed 证明**：`Descriptor`（或直接用 `entry.metadata`，`ListCheckpoints` 已免费带回，`:2165-2170`）+ 一次 `ChainBlocks`（`:4687-4748`，纯 DB）+ 一次批量 `HasObject`（复用 `:4279-4292` 的 `SELECT hash FROM objects WHERE hash IN (…)`）；否则可能发布引用缺失分片的毒检查点（`.inc:3212-3219` 已明确不再把 O(context) 条 `kv` 只引用塞进提交期校验）

**另 9 条不变量（摘要）**：parent-adopt 失败 ⇒ 整段重导 ⇒ 超预算丢点（`.inc:1557-1560` + `EXPERIENCE-20261004.md:371/380/382`）；`issued` 前移点唯一（`:1586`）且筛子不得前移；`reservation` 记账依赖 `state->kv` 各 bundle 的 `bytes` 求和（`:1582-1584`）；`state->inherited` 持有 v4 root 的 `.lease`（LOCK_SH，`:1466-1478`）必须保留；`chain.enabled` 时不再登记 `kv` 只引用（`:3212-3219`）；provenance 语义分叉（直连要求相等 `:1579-1580`，回退只要求自校验 `:1618/1600`）；identity 口径（`adoptFrom` 只传 key，`:1849` 用 owner identity）；3 轮 × 20 ms 是「读己所写」窗口；`ListCheckpoints` 对每行都 `Json::parse`（`:2169-2170`）
