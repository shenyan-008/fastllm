> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# Qwen3.5 前缀缓存三层实现计划

日期：2026-10-09  
状态：已拍板产品行为已落盘；仅完成本地文档和静态审计，产品代码未修改，构建和运行验收未执行。首次接手曾按用户当时的指令做过远端只读核对；此后用户要求先本地完成，文档更新期间没有连接服务器。

本文与 [三层合同](prefix-cache-three-tier-contract.md)、[当前交接](prefix-cache-three-tier-handoff-20261009.md)
共同记录本窗口已经确定的要求。旧 `AGENT_HANDOFF.md` 中的 10 月 7 日验收和
`SSD_CACHE_REWRITE_PLAN.md` 中的历史测量不能证明本三层方案已经实现或通过。

## 0. 已拍板的合同（后续实现不得重新解释）

以下内容已经由用户确认，后续只允许按此实现：

- L1 是 GPU 热缓存，L2 是 L1 放不下时的主机扩容；同一逻辑页不得同时作为 L1/L2 可用页。
- L1 有压力时先把旧页迁移到 L2；只有 L1+L2 都满，才淘汰 L2 中已有 SSD durable 副本的旧页。
- 被淘汰页再次需要时，直接从 SSD 恢复到 L1；SSD 读取的临时 I/O buffer 不属于 L2。
- SSD 是备份层。每次推理只保存已经完成、连续、页对齐的**输入前缀**，不保存生成 token。
- 正常负载下优先提高后台写盘速度、让 SSD 持久化延迟尽量接近实时；排队或容量错误只是持续过载、设备故障或没有安全回收页时的兜底。
- SSD 配额满时按**最早写入的安全存活检查点先淘汰**，给新的检查点让路；不增加 TTL 规则，也不永久保留某个“最长检查点”。正在读取或被在途写入实际依赖的对象必须保活；仅在 L1/L2 驻留不构成永久保护 SSD 检查点的理由。
- 所有代码先在本地 `E:\Github\LLM\fastllm` 完成，再一次性同步服务器；此前不得连接服务器、构建或重启线上服务。

## 1. 最终产品语义

本方案只保存**输入前缀**。一次推理产生的输出 token 不进入 SSD 检查点；下次请求复用输入前缀后，生成部分重新计算。

运行时只有 L1 和 L2 两个缓存层：

```text
L1：GPU paged KV 热缓存
L2：主机内存中的 GPU 溢出页
L3：SSD v4 输入前缀持久副本
```

核心不变量：

1. L1 和 L2 对同一逻辑页互斥。同一页迁移完成前不能在两层同时作为可用页发布。
2. L1 有压力时，先把未被引用、可回收的旧页迁移到 L2；页面刚写入 L1 时不能复制一份到 L2。
3. L1+L2 总容量都满时，才从 L2 淘汰旧页；被淘汰页必须已经有 SSD `DURABLE` 副本。
4. SSD 可以和 L1 或 L2 同时保存同一页，因为 SSD 是备份层；“禁止重复”只约束 L1/L2。
5. L2 命中必须提升到 L1；H2D 和 GPU trie 接管成功后，删除 L2 的运行时页。
6. SSD 命中使用临时 I/O 缓冲直接恢复到 L1，不能调用 SSD→L2 的导入路径，也不能把该缓冲登记到 L2。
7. 命中选择先得到 L1/L2 的完整连续候选，再查询 L3；三层候选按身份、provenance、布局、组件完整性和长度选择最长者。
8. 当不存在安全的 L1→L2 或 L2→淘汰路径时，新请求返回明确的 `capacity_unavailable`，由调用方重试。请求线程不无限等待 SSD。
9. SSD 淘汰后撤销该检查点的可命中状态，更新一本账中的 L3 位置和持久副本有效性；不能沿用过去的 `DURABLE` 标志声称已淘汰的数据仍可恢复。如果三层都没有合法候选，就重新计算输入前缀。

迁移期间允许 DMA 所需的临时目标缓冲，但它只属于 `MIGRATING`，不能同时作为 L1/L2
两份缓存提供命中；提交迁移后源层移除。SSD 读写暂存和 L2 容量分别计账，暂存数据用完
即释放，不能把未登记的长期主机备份改名成“临时缓冲”。

“最旧”在本方案有两个明确口径：L1/L2 沿用安全页的最近使用顺序和引用保护；SSD 按最早
提交顺序 FIFO。当前确定的是 SSD 满后保新淘旧，没有授权为 L1/L2 另改淘汰排序。

## 2. 当前实现审计结论

以下结论来自本地 `master` 工作树 `968bba16bda6fbda8fd8f990538dea42ee30122f` 的静态审计：

| 位置 | 当前行为 | 与目标的差距 |
| --- | --- | --- |
| `src/models/qwen3_5_spill.inc:339` | 注册 `manager->onRecordPage`，页面刚写入 GPU trie 就排队 D2H | L2 被当成 L1 的提前备份，不是 L1 满后的扩容 |
| `src/models/qwen3_5_prefetch.inc:35`、`68-115` | 启动/后台提示调用 `Import(..., hostOnly=true)`，再调用 `Qwen35StoreHostKV` | 违反禁止 SSD→L2 预热 |
| `src/models/qwen3_5_persistent.inc:2986-3008` | L1 或 L2 命中后直接返回 | 短 L2 命中会遮蔽更长 L3 候选 |
| `src/models/qwen3_5_persistent.inc:1811-1814` | `length > ctx->inputTokens` 或非页边界时不捕获 | 这是输入前缀方案的边界，应保留，不扩展到生成 token |
| `src/models/qwen3_5_spill.inc:468-592` | L2 命中复制到 GPU 并 `Record`，没有成功后的 L2 删除 | L1/L2 可能同时保留同一页 |
| `src/fastllm.cpp:6134-6147` | `onRecyclePage` 回调后，分配器立即把页引用设为 1 并交给新写者 | 不能简单把 `onRecordPage` 改名；异步 D2H 会和页重用竞争 |
| `src/fastllm.cpp:6339-6341` | `Record` 内调用 `onRecordPage` | 现有 hook 的时点是页写入，不是回收 |

## 3. 业界调研及可借鉴边界

没有一个 vLLM、SGLang 或 TensorRT-LLM 方案可以原样满足本合同；它们的成熟点可以组合使用。

### vLLM

官方 `OffloadingConnector` 会把已完成的 GPU block 异步复制到 CPU，并支持 secondary tier；但官方明确规定只有 CPU primary tier 能直接访问 GPU，GPU 与 secondary tier 之间必须经过 CPU primary tier。[KV Offloading Usage Guide](https://docs.vllm.ai/en/latest/features/kv_offloading_usage/)

它还提供 `offload_prompt_only=true`，与本项目“只持久化输入前缀”的范围相符；其异步 DMA、固定容量、读写队列和 block 事件可以参考，但不能采用它的 SSD→CPU→GPU 数据路径作为本项目的 L2 语义。

vLLM 官方指标还明确区分“写系统调用返回”和 `fsync` 持久化：前者不等于 durable。[Production Metrics](https://docs.vllm.ai/en/latest/usage/metrics/)

### SGLang HiCache

SGLang 官方把 GPU、host、storage 分为 L1/L2/L3，HiRadixTree 记录连续 token span 的层位置；它提供 `write_back`、`write_through`、`write_through_selective`，并提供 `best_effort`、`wait_complete`、`timeout` 三种预取策略。[HiCache System Design](https://docs.sglang.io/docs/advanced_features/hicache_design)

这些策略适合借鉴到容量控制和后台队列，但其官方流程会把 L3 预取进本地 L2，也允许同一节点在多个层有副本，因此不能直接作为本项目的拓扑实现。

### TensorRT-LLM

TensorRT-LLM 的成熟 L1/L2 机制是：GPU block 淘汰时复制到 secondary，secondary block 仍可搜索；命中时再复制回 GPU。其淘汰使用优先级和 LRU，并要求引用中的 block 不能被淘汰。[KV Cache System](https://nvidia.github.io/TensorRT-LLM/1.1.0/features/kvcache.html)

其 KV Cache Connector 还规定，请求结束时如果异步保存仍在进行，调度器必须等待保存完成后才能释放请求的 GPU block；这正是本项目 page lease/D2H event 的参考。[KV Cache Connector](https://nvidia.github.io/TensorRT-LLM/features/kv-cache-connector.html)

TensorRT-LLM 的 connector、speculative 和 tier reassignment 仍有自己的限制，不能替代本项目的 v4 durable catalog、linear/DFlash 和多模态状态协议。

## 4. 运行时账本和状态机

不能再用 GPU trie、host spill pool 和 SSD catalog 各自记账后拼接一个 tier 字符串。为每个 canonical page identity 建立统一页账本。身份至少包含：

```text
model identity + family + prefix page hash + parent hash + provenance
+ dtype/layout + TP rank/layer/KV side + multimodal page key
```

每条账本记录至少包含：

```text
runtime_tier: NONE | L1 | L2 | MIGRATING
runtime_state: RESIDENT | RECLAIM_PENDING | PROMOTE_PENDING | EVICT_PENDING
durable_state: NONE | WRITE_PENDING | DURABLE | FAILED
page lease/refcount
CUDA producer/D2H/H2D event
L1 page id / L2 host allocation id / L3 checkpoint-object id
failure reason and terminal sequence
```

L1/L2 的 `runtime_tier` 只能有一个；`durable_state=DURABLE` 可以和 L1 或 L2 同时存在。

## 5. L1→L2 迁移协议

不能直接在 `onRecyclePage` 中启动现有异步 worker，因为当前分配器在回调后立即复用 page id。需要把页分配器和 spill worker 改成延期回收协议：

1. 分配器在 `pageIndexLocker` 内选择 refcount 为零、符合 LRU/leaf 规则的 victim。
2. 将 victim 从可分配 trie 集合摘下，账本置为 `MIGRATING/RECLAIM_PENDING`，增加迁移 lease；在迁移完成前，新分配不能拿到该 page id。
3. 在真实 producer stream 上记录 event；后台 D2H 等待 event 后读取完整页。请求线程不等待 D2H。
4. D2H 完成后，在 L2 账本中原子发布 host page，并释放 GPU page 的迁移 lease；此时 GPU page 才回到 free pool。
5. D2H 失败时，GPU page 不得静默重用；记录 `FAILED`，按容量策略返回 `capacity_unavailable` 或保留可恢复 owner。
6. 如果没有备用 GPU page 可以等待迁移完成，分配器不能覆盖正在迁移的旧页；这不是把页复制两份，而是暂时拒绝无法安全准入的分配。

优先实现一个明确的 `RecycleTicket`/`DeferredPageRelease` 内部协议，而不是让回调跨线程持有 `pageIndexLocker` 或依赖后台线程事后减少已经被新请求占用的 refcount。

## 6. L2 淘汰、提升和 SSD 直达

### L2 淘汰

当 L1 和 L2 的运行时容量都满时：

1. 只选 `durable_state=DURABLE`、无 reader/restore/write lease 的 L2 页。
2. 从统一账本、host pool、local candidate index 原子删除。
3. SSD durable 对象保留；如果 L3 目录也需要容量，交给单独的 L3 GC，不在 L2 淘汰路径中重新读写 SSD。
4. 没有可安全淘汰页时返回 `capacity_unavailable`，不能丢掉尚未 durable 的唯一副本。

### L2 命中

1. 以无副作用查询得到完整连续的 L2 page list，并取得 promotion lease。
2. 分配 L1 页，异步 H2D；H2D event 完成后执行现有 GPU `Record/restore` 协议。
3. GPU trie 和统一账本确认接管成功后删除 L2 host page；失败则释放新 L1 页并保留 L2 页。

### SSD 命中

1. 查询 L3 catalog 时只接受 identity、provenance、dtype/layout、v4 校验和完整组件都合法的输入前缀，选择后取得读保护并复核版本，避免查询后被 FIFO 淘汰造成悬空。
2. 使用有界临时 I/O buffer 读盘、校验、解包；这个 buffer 不是 L2，也不得调用 `Qwen35StoreHostKV`。
3. 直接分配 L1 GPU pages，H2D 后执行现有 `Record/restore` 协议；完整组件和 GPU 页面被请求实际接管后才报告命中。若同一身份页已在 L1，就保护并复用；若在 L2，就纳入迁移或在提交时移除对应 L2 页，不能产生重复驻留。
4. 失败时释放 GPU pages 和临时 buffer，保留 SSD 对象，不生成 L2 副本。

## 7. 最长前缀选择

`Prepare` 必须拆成“查询候选”和“采用候选”两步，查询不能产生迁移或 SSD→L2 写入：

1. 从 GPU trie 得到 L1 每页的位置，不因某一页缺失就误报完整前缀。
2. 从统一账本得到 L2 页的位置，和 L1 页按 parent hash/page sequence 合并，计算跨 L1/L2 的连续完整前缀。
3. 对尚未由本地页完整覆盖的长度查询 L3 `CheckpointLengths/MatchPrefixes`。
4. 在 L1、L2 组合候选和 L3 候选中选择最长的合法完整前缀。
5. 只有选择完成后才执行 L2 promotion 或 L3 direct-to-L1 restore。

因此 L2=131072、L3=157696 时必须选择 157696 的 L3 候选；L2 不能提前返回遮蔽 L3。

## 8. SSD 后台写盘：第一优先是吞吐和低延迟

SSD 只保存输入前缀。每个完整、页对齐的输入检查点由后台 worker 写入。正常路径的目标不是把请求推入等待队列，而是让后台消费速度稳定高于检查点产生速度，使持久化延迟接近实时。

旧 `SSD_CACHE_REWRITE_PLAN.md` 的历史版本曾测得 SSD O_DIRECT 约 2.5 GB/s，并发现重复哈希、累计状态元数据处理和提交装配的 CPU 开销；这些不是当前库的性能证明。当前代码已有多 lane、D2-stream、去重和单 CommitActor，不能把“再加线程”本身算作提速。先按以下阶段测量，优化实际占用关键路径的环节：

1. **增量对象而非累计重写**：新的完整 KV 页只导出一次，已准备或已 durable 的对象按真实拥有权复用，manifest 增量追加新引用。linear/MTP/DFlash 是各个恢复边界的独立状态，不能认为长检查点自动包含短检查点的状态，不得借“增量优化”省略必要快照。
2. **D2H、哈希、打包与提交流水化**：保持固定数量 pinned slots 和有界 HostLimit；D2H 完成一个 chunk 就交给独立 hash/pack 队列，CommitActor 只处理已验证小元数据和对象引用。
3. **复用并验证并行流水**：多 lane 并行 D2H/哈希/编码，同一 canonical root 仍由单 CommitActor 按 sequence 提交；线程数、槽位数及批大小先保持既有配置，调整必须有新库测量依据。
4. **批量提交和去重**：同一时刻已经 ready 的小 checkpoint 合并一次 sync/SQL，不为凑批额外 sleep；相同完整身份和对象摘要的数据复用，但所有需要发布的检查点仍有独立终态，不以“保最新”为由取消已接收旧任务或挖空引用链。
5. **减少同步次数但不降低 durable 语义**：允许在一个受控 batch 内完成对象、manifest、控制日志和索引同步；任何 syscall 返回、内存可见或 SQL transaction 成功都不能单独标为 durable。
6. **读取/写入队列隔离**：SSD read worker 与 background write worker 分开计数和限流；请求级 SSD 读取优先级高于非必要维护写入，但不能把 SSD 命中写进 L2。
7. **实时指标**：每轮记录 `capture_cpu_ms`、D2H copy wall、hash CPU sum/critical wall、pack wall、actor queue、object write、sync/fsync、catalog apply、end-to-end durable latency、pending bytes、oldest ticket age 和 durable throughput。吞吐按实际唯一字节统计，CPU 累计时间不能当墙钟；没有这些指标，不能宣称“写盘变快”。
8. **保证完成所需空间**：在既有 HostLimit 内为 copy、hash、提交保留最小执行窗口，不能把所有空间都分给待写快照；共享 allocation 只计费一次，但不得“归还额度”后长期保留实际数据而无限排队。D2H 完成、host owner 接管后及时释放 GPU lease，不等 fsync 才释放 GPU。

输入阶段完成时记录本请求最后一个合法输入检查点和写盘票据，推理结束后由后台完成其
持久化并报告结果；复用已经 durable 的检查点无需重写。请求结束不等待磁盘，也不能
擦除仍在工作的票据所有者。取消请求只要求保留取消前已完成、已捕获的合法输入检查点，
不能伪称未算完的输入已经持久化。非整页尾部保留既有合法恢复边界，下次计算未缓存尾部，
不扩展到生成态或未经验证的 linear/DFlash 边界。

写入过程至少经过：

```text
CAPTURED → D2H/pack → HASHED → OBJECT_WRITTEN → MANIFEST_COMMITTED
→ CATALOG_COMMITTED → DURABLE
```

只有 payload、控制日志/manifest 和需要持久化的索引都完成同步后，统一账本才标记 `DURABLE`。系统调用返回不能直接当 durable。

### 8.1 容量只作为吞吐不足时的兜底

正常容量处理顺序：

1. 先做正常 L1→L2 迁移。
2. L1+L2 满时，先淘汰已有 SSD durable 副本的 L2 页。
3. SSD 配额满时，按 `roots.live=1` 的提交顺序从最早检查点开始淘汰；每次淘汰先追加 v4 `ERASE`、撤销可见性，再由独立 Compact 按可达对象回收物理空间。
4. 淘汰候选若被活动读句柄或在途写入保护，就跳过并检查下一个更晚候选。退出旧检查点可见集合不等于删除其所有对象：新的检查点、读者或写者仍用的共享对象必须保留。
5. 若只是短暂写盘落后，优先由后台流水和预留 completion workspace 追平；不能立即把正常请求判为失败。
6. 只有持续过载、设备故障、队列达到硬上限或没有安全回收页时，才返回 `capacity_unavailable`，由调用方重试。

服务器内部有界等待、暂停预填和抢占重算已经讨论过，但没有被用户选为本次的新默认行为。
当前兜底仍是无安全空间时明确返回容量错误；正常路径必须先提速、迁移和安全回收。
禁止无界等待、把 L2 变成 SSD 写入队列，或把未 durable 页静默丢弃。

### SSD 回收决策已拍板

SSD 是有界持久缓存，不是永久档案。配额满时采用 FIFO：最早写入且当前安全可回收的存活检查点先退出可见集合，给最新写入让路。不存在 TTL，也不人为保留某个“最长检查点”；候选顺序按提交顺序，实际对象释放遵守读写 lease 和共享引用。v4 对象字节不在生产写路径直接 unlink，而由 `ERASE` 后的 Compact 按存活根、活动读者及在途写者的可达集合回收。

仅因页面位于 L1/L2，不永久 pin 整个 SSD 检查点；FIFO 退出后必须更新页面账本，查询到
三层都无合法副本时重新计算。L2 要释放一页时仍须确认它当前的 SSD 副本有效，不沿用
过期 durable 标志。所有旧对象被读写保护、回收赶不上或新检查点大于可容纳容量时，才
进入容量不足终态。

现有 v4 已有 `ORDER BY sequence ASC`、`ERASE` 和 FIFO 回归，可沿用。必须额外验证
真实磁盘空间：`roots.live=0` 只撤销可见性，尚未 Compact 的 bytes 仍占 SSD；不能把
逻辑 LiveBytes 的下降当成已腾出物理空间。Compact 暂存空间、控制日志与失败回收都需
记入配额，并证明新提交没有因 GC 丢掉其共享对象。

## 9. 实施顺序

1. 只读审计并补齐 T0 store 探针：页位置账本、durable gate、最长候选选择、SSD 不进入 L2。
2. 修改 `include/fastllm.h`、`src/fastllm.cpp` 的 page recycle 延期协议和 lease/refcount 保护。
3. 修改 `src/models/qwen3_5_spill.inc`：L2 只接收真正 recycle 页；L2 promotion 成功后删除 host 页；删除 SSD host-only publish 依赖。
4. 修改 `src/models/qwen3_5_prefetch.inc`：禁用启动/后台 SSD→L2 预取；保留请求级 reader/worker。
5. 修改 `src/models/qwen3_5_persistent.inc`：无副作用 L1/L2 查询、最长 L3 选择、direct-to-L1 import、统一账本、DURABLE gate 和容量终态。
6. 修改必要的 Qwen3.5 调用点，确保 linear、DFlash/MTP、multimodal span、identity/provenance 与输入前缀 checkpoint 同步。
7. 先在本地完成并审查全部源码、回归和文档修改，形成明确文件清单，之后才能统一同步；不把已有 evidence 删除状态或其他文件变化同步为远端删除。
8. 同步后按 SM75、`make -j30 fastllm_tools` 构建，记录新库 hash；先跑 CPU/store 回归，再跑压缩 T1，最后才进行一次完整 GPU smoke/验收。失败返回本地修复，经完整核对后再同步，不能变成直接在远端编辑。

## 10. 验收证据

必须在新库上重新取得以下证据：

- 启动日志没有 SSD→L2 预热；
- 页面刚写入 L1 时 L2 不增长；只有真正回收后 L2 增长；
- 同一页不会同时出现在 L1/L2；
- L2 命中提升成功后 GPU page 可用且 L2 页删除；
- L1/L2=131072、L3=157696 时实际采用 L3 157696，恢复目的地为 L1；
- L1/L2/L3 同时有候选时选择最长连续合法前缀；
- SSD direct restore 不调用 host-only publish、不增加 L2；
- SSD 满时最早安全可回收检查点被淘汰，新检查点成功写入并可读回；淘汰动作可观测，且不会删除在途检查点仍引用的对象；
- 持久化只含输入前缀，生成 token 不写 SSD；输入结束、推理结束、取消和关闭均有明确票据终态；
- FIFO 后一本账不再把被淘汰 SSD 根记为可命中，物理回收覆盖共享对象、读写保护和磁盘配额；
- `write_skipped=0`、`gpu_pin_budget=0`、`v4_object_missing=0`、`parent-adopt failed=0`、`degraded=0`，或每个异常有明确终态；
- SSD v4 CPU/store、输出正确性、读写速度、请求延迟和关闭排空均在新库上复测。

## 11. 验证分层和部署纪律

- T0：无 GPU 的 store 级回归，验证 durable/失败/最长候选/取消和 direct-restore 计划。
- T1：压缩 GPU pin、checkpoint interval、host limit 的短跑，验证 recycle、L2 溢出、L2 promotion、L3 longer-hit；禁止用 147456/256K 长跑定位问题。
- T2：完整 GPU smoke/验收只允许一次，失败先回 T0/T1 定位。
- 所有代码先在 `E:\Github\LLM\fastllm` 完成；在本地全部修改完成并审查前不连接 `sy@192.168.3.10`。
- 同步后才在服务器构建：SM75、`make -j30 fastllm_tools`；重新记录新库 SHA256。
- 不执行 push、reset，不恢复或删除仓库已有 evidence 删除状态；旧线上服务不自动重启，旧日志不能作为新库证据。

## 12. 本方案明确不做的事

- 不保存生成 token，不扩展为完整推理结果恢复。
- 不把 SSD 检查点预热到 L2。
- 不把 SSD 读的临时 buffer 登记成 L2。
- 不用日志中的 `tier=L2` 代替 GPU page 接管证据。
- 不把 vLLM 的 CPU staging 或 SGLang 的 L3→L2 prefetch 直接复制到本项目。
- 不在没有 durable 副本时静默释放 L2 唯一运行时页。
- 不用 TTL 或“永久保留最长检查点”替代已拍板的 SSD FIFO 淘汰。

## 13. 剩余验收口径与工程测量

三层结构、持久化范围、SSD FIFO、正常路径提速和最终容量错误的产品行为已经确定。
本轮授权覆盖方案文档；它不等于实施代码、同步、构建、启动或重启服务的授权。

还有两项数值验收口径没有约定，不应编造：

1. 用户所说“实时落盘、延迟最低”对应多大的 p95/p99 durable 延迟、允许多大的请求延迟
   增量。后台速度持续不低于产生速度和不持续积压是基本门槛，但不能等价于零延迟。
2. 用哪种模型、输入长度、并发数和冷/热请求比例检验上述指标。实现前可以沿用当前部署
   配置建立新库基线，量化承诺在测量后按该负载确认，不另造大量长 GPU 调试。

以下工程细节按已有协议和测量确定，无需让用户逐个选择数据结构或线程实现：

- 在规定负载下报告 durable 延迟 p50/p95/p99、后台吞吐、待写队列长度和最老 ticket 年龄；目标是后台消费速度不持续落后于检查点产生速度。
- 用 T0/T1 证明 FIFO `ERASE`、对象可达性、在途读写保护和重启恢复；再用一次完整 GPU smoke 验证真实 L1/L2/L3 路径。
- 测量 FIFO 淘汰造成的重算比例、SSD 读写速度和请求延迟；如果结果不能满足目标，再基于数据讨论线程数、批大小和 I/O 参数，不改变已冻结的层语义。

## 14. 方案证据边界

本轮完成的是主要本地调用链静态审计、相关官方资料查阅和方案落盘，没有当前新实现的
构建或运行证据。先前子代理取得了回收后立即复用、输入长度捕获门和官方拓扑差异等
发现，但多份完整报告因模型容量错误中断；本文件不声称继承了完整独立审查或性能认证。
执行时仍须验证多池一致性、D2H event 所属 producer、跨层无洞连续覆盖和 FIFO 物理回收。
