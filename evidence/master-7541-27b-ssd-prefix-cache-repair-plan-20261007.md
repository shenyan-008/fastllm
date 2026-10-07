# Qwen3.8-27B SSD 前缀缓存恢复修复方案

- 日期：2026-10-07
- 状态：方案已落盘，等待实现批准
- 代码基线：`master@7541ce1429a8c9c9a38afe559b4b95576f1630ea`
- 构建库：`build-master-7541-sm75-unit-20261007/tools/ftllm/libfastllm_tools.so`
- 构建库 SHA256：`dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e`
- 模型：`/mnt/nvme/Qwen/Qwen3.8-27B-FP8`
- 本文件只记录方案和验证合同；本轮未修改产品源码、未构建、未启动服务。

## 1. 已验证现状

### 1.1 请求路径没有等待 SSD

当前 `Qwen35PersistentCache::Prepare()` 在 GPU/RAM 没有可用前缀时，把请求放进后台预取队列后返回：

- `src/models/qwen3_5_persistent.inc:2716-2743`
- 代码注释明确写着：请求使用 GPU/RAM 状态，或在 SSD 预取时继续计算。

后台 `PrefetchWork()` 使用 `Import(..., hostOnly=true, ...)`：

- `src/models/qwen3_5_prefetch.inc:24-44`
- 读取成功后先发布主机页；后台 GPU promotion 是 best effort，不接管已经执行的请求。

256K restart 证据：

- `evidence/master-7541-27b-256k-restart-20261007/server.log:280`：`startup prefetch dispatched: warmed=0 host_bytes=0`
- `server.log:392-393`：请求开始后才出现 `loaded: tokens=16384` 和 `prefetch: result=ready`
- `server.log:575`：首请求完成 `Long Prefill ... 40978/40978`
- `server.log:2776`：`restore_hit_pages=0`

因此“后台读到 SSD”不能算“该请求命中 SSD”。

### 1.2 L2 是独立的可选主机 KV 溢出层

- `src/models/qwen3_5.cpp:10440-10453`
  - `FASTLLM_PREFIX_CACHE_L2_HOST_KV_MB` 默认 512 MiB。
  - `FASTLLM_PREFIX_CACHE_L2_HOST_KV` 控制开关。
- `tools/fastllm_pytools/util.py:597-605`
  - 配置 SSD 目录时会自动 `setdefault("FASTLLM_PREFIX_CACHE_L2_HOST_KV", "1")`。
- `src/models/qwen3_5_spill.inc:324-379`
  - GPU `PagedCacheManager::onRecordPage` 注册后台 D2H 溢出钩子。
- `src/models/qwen3_5_spill.inc:133-215`
  - 后台线程执行 D2H、写入主机页池，完成后释放 GPU 页租约。

L2 不是 SSD 写入预算，也不是完整 SSD checkpoint。它当前主要保存 full-attention GPU KV 页；线性注意力状态和 DFlash 状态仍由快照结构保存。

### 1.3 SSD 写入链已经存在，不新增第二套 L1→SSD writer

当前写入链：

```text
模型快照 Capture
  -> laneQueues
  -> 模型侧 D2H/哈希/组批 worker
  -> 唯一 SSD store actor 提交
```

源码证据：

- `src/models/qwen3_5_persistent.inc:448-465`：worker 数量默认 4，最多 16；不同请求可并行，同一请求保持 lane 亲和。
- `src/models/qwen3_5_persistent.inc:1636-1901`：Capture、页租约、入队。
- `src/models/qwen3_5_persistent.inc:2014-2029`：Export/Commit。
- `src/models/qwen3_5_persistent.inc:2577-2602`：后台 worker 消费。
- 当前 256K 日志：`server.log:272` 显示 `write workers = 4`。

不新增“每个 GPU 页单独 fsync 到 SSD”的写入器；否则会重复写入、破坏完整 checkpoint 语义并增加写放大。

### 1.4 当前 master 基线

只读核对结果：

- 当前分支：`master`
- HEAD：`7541ce1429a8c9c9a38afe559b4b95576f1630ea`
- 相对 `origin/master`：本地 ahead 437；本轮未 fetch，不能声称等于远端此刻最新提交。
- 已跟踪源码无修改；已有未跟踪 evidence/log 文件保留。

## 2. 最终产品行为合同

### 2.1 层级定义

```text
L1：GPU PagedCacheManager
L2：可选的主机内存 KV 溢出/热缓存
L3：SSD 持久 checkpoint
```

### 2.2 查询顺序

必须按以下顺序查询：

```text
L1 -> L2（开启时） -> L3 SSD
```

### 2.3 搬运路径

```text
L1 命中：GPU 直接使用
L2 命中：主机内存 -> GPU
L3 命中：SSD -> 一次性读取缓冲 -> GPU
```

SSD 命中不强制经过 L2。这里的“直接到 GPU”表示不把整份 checkpoint 作为 L2 缓存保留；底层仍可使用有界 CPU/pinned staging buffer。

L2 开启时只承担：

- GPU 页溢出后的主机副本；
- 后续本机快速复用；
- 可选后台预取。

L2 关闭时，SSD 仍必须可写、可读、可恢复；关闭 L2 不能关闭现有 SSD writer。

### 2.4 请求等待合同

请求只有在完成 SSD 元数据查询并确认存在匹配 checkpoint 后，才进入等待状态：

```text
明确存在 SSD checkpoint -> WAITING_FOR_SSD_KV -> SSD restore -> GPU adopt -> 继续请求
没有 SSD checkpoint -> 不等待 -> 正常计算
SSD restore 失败/超时 -> 记录 miss/failure -> 正常计算
```

等待必须是有界的；不能让请求线程无限阻塞。推荐请求调度器状态，而不是占用 CPU 线程空转。

SSD restore 成功后必须通过模型自己的恢复路径更新：

- GPU 页表；
- `cacheLen`/当前 token 位置；
- 线性注意力状态；
- DFlash/MTP 状态；
- provenance/identity。

禁止直接旁路赋值 `ctx->cacheLen`。历史记录表明该做法会绕过页账并导致崩溃：`EXPERIENCE.md` 中“SSD 移植中用错修法”条目。

## 3. 统一账本（三合一）

“三合一”不是把三层物理内存合成一块，而是为同一前缀建立一份逻辑状态：

```text
PrefixRecord {
    key / identity / provenance / length
    gpu_ready
    host_ready
    ssd_ready
    loading_state
    component_mask
}
```

`component_mask` 至少区分：

- full-attention KV；
- linear-attention state；
- DFlash/MTP state。

只有请求所需组件全部 ready，才允许报告完整 `CACHE-HIT`。当前 L2 只保存 full-attention KV，因此不能仅凭 L2 页存在就宣称整个混合模型前缀已经命中。

## 4. L2 配置合同

拟议配置（名称为方案名，不是现有可用参数）：

```text
--prefix_cache_l2 off|on       默认 off
--prefix_cache_l2_gb <N>       开启时默认 4 GiB
```

规则：

- 默认关闭 L2；
- 开启 L2 时默认 4 GiB；
- 4 GiB 对本模型 full-attention KV 的理论净容量约为 131072 tokens；实际可用容量还要扣除辅助状态、临时缓冲和主机其他用途；
- 显式 `off` 必须阻止 L2 worker、GPU 溢出钩子和 L2 主机池分配；
- L2 关闭不影响 SSD writer、SSD metadata lookup 和 SSD→GPU restore；
- 不兼容旧数据/旧缓存：开发阶段使用新的 cache namespace/storage identity；旧缓存不读取、不迁移、不删除。

## 5. 终端可观测性合同

后台读到 SSD 与请求命中必须使用不同日志格式。

### 5.1 查找

```text
[PrefixCache] lookup: tier=L1 state=HIT cached_tokens=<N>
[PrefixCache] lookup: tier=L2 state=HIT cached_tokens=<N>
[PrefixCache] lookup: tier=L3(SSD) state=HIT candidate_tokens=<N>
[PrefixCache] lookup: state=MISS reason=<reason>
```

### 5.2 SSD 请求恢复

```text
[Prefix SSD] request-restore-begin: key=<prefix> candidate_tokens=<N>
[Prefix SSD] request-restore-progress: bytes=<done>/<total> elapsed_ms=<...> speed_mib_s=<...>
[Prefix SSD] CACHE-HIT: tier=L3(SSD) cached_tokens=<accepted> requested_tokens=<...> read_bytes=<...> read_ms=<...> speed_mib_s=<...> gpu_restore_ms=<...> total_ms=<...>
[Prefix SSD] CACHE-MISS: reason=<...>
[Prefix SSD] CACHE-RESTORE-FAILED: error=<...> fallback=compute
```

进度日志按固定时间或固定字节间隔输出，不能每个小对象刷屏。

只有同时满足以下条件才允许输出 `CACHE-HIT`：

1. 元数据找到匹配 checkpoint；
2. SSD 内容完整读取并校验；
3. GPU 页和模型状态已经恢复；
4. 请求实际从该前缀继续执行。

后台 `loaded`/`prefetch ready` 单独标记 `phase=background`，不能作为请求命中证据。

## 6. 读写性能保护

本轮修复的硬约束：

- 不改变现有 SSD writer 的 4 worker + 单 store actor 结构；
- 不把 L2 读取强制插入 SSD→GPU 的关键路径；
- 不关闭现有 D2H/哈希/组批并行；
- 不降低现有读写吞吐；
- SSD 读取并发必须有界，不能让读取抢光写入队列、CPU 或内存带宽；
- page lease 必须持续到 D2H/SSD 所需的数据已经安全提交；
- 失败不得静默丢 checkpoint 或产生悬空引用。

## 7. 延后问题

历史上曾观察到“无推理时仍有约 4 个线程接近/达到 100% CPU”。本轮不把它混入缓存恢复修复：

1. 先完成 SSD 请求恢复、L2 配置、统一账本和读写回归；
2. 确认读写速度、写入完成率、SSD 命中和输出正确性没有回归；
3. 再单独采集空闲 CPU、线程名、线程状态、调用栈、磁盘读写和 GPU 利用率；
4. CPU 空载问题单独提交、单独验证；
5. 本条历史现象本轮没有重新采样，不能当作当前事实。

## 8. 实现顺序与验收

### 阶段 A：配置和账本

- L2 显式开关和 GiB 配置；
- 新 cache namespace/storage identity；
- PrefixRecord tier/component 状态；
- 不读取旧缓存。

### 阶段 B：请求恢复

- L1/L2/L3 查询顺序；
- SSD candidate 明确命中后进入有界等待；
- SSD→GPU restore；
- 正常模型 adopt；
- 超时/失败回退计算。

### 阶段 C：可观测性

- 查找、开始、进度、完成、失败日志；
- `cached_tokens` 必须是请求实际采用值；
- 后台预取日志与请求命中日志分离。

### 阶段 D：CPU 延后排查

- 仅在 A-C 完成且读写回归通过后执行；
- 新建独立 evidence 目录；
- 不与缓存修复共用改动或结论。

### 必须验证的结果

- L2 off：L1 命中、SSD 命中、SSD miss 三种路径；
- L2 on：L1 命中、L2 命中、SSD 直达 GPU、SSD miss；
- SSD 命中日志与实际 `cached_tokens` 一致；
- SSD 加载耗时、字节数、速度可复核；
- SSD 后台 4 worker 写入结构不变；
- 读写吞吐不低于修复前基线；
- 输出/token ids 正确；
- 失败/超时不产生悬空 checkpoint；
- 最后再单独排查空闲 4 线程满载。

当前状态：方案已落盘，等待实现；产品源码、构建产物和运行状态均未改变。

## 9. 已核对的业界实现

以下内容来自本机固定源码/文档副本，版本指纹如下：

- SGLang：`d82d653f96830832096d51c43baffaaeb13819a8`
- vLLM：`708c2495c0c6d0fc576224ecfc54efacc6414981`
- LMCache：`1a4b40b1d79b0e76244f127f96ee0982f8bd270f`

### 9.1 SGLang HiCache

- `docs/docs/advanced_features/hicache_design.mdx:69-75`
  - 一个 HiRadixTree 节点记录其 KV 位于 GPU、CPU、L3 或多个层；
  - 先查本地 L1/L2，缺失部分从 L3 预取；
  - 预取完成后才把所需 KV 送入 GPU 计算。
- `docs/docs/advanced_features/hicache_best_practices.mdx:66-75`
  - 提供 `best_effort`、`wait_complete`、`timeout` 预取策略。
- `python/sglang/srt/mem_cache/unified_radix_cache.py:2077-2095`
  - `wait_complete` 不提前终止；`timeout` 使用有界超时。

本项目借鉴：层级账本、明确等待策略和超时策略；不直接复制 Python 实现。

### 9.2 vLLM

- `vllm/v1/core/sched/scheduler.py:1260-1275`
  - 远端 KV 传输未完成时，请求进入 `WAITING_FOR_REMOTE_KVS`，暂不进行新的计算；
  - 传输成功或失败后，调度器再恢复请求并决定继续使用缓存或回退计算。

本项目借鉴：请求等待应是调度状态，不应让 CPU 线程无限空转。

### 9.3 LMCache

- `lmcache/v1/cache_engine.py:873-876`
  - 明确记录某些场景可以直接走 disk→GPU，避免无必要的 disk→CPU→GPU；
- `lmcache/v1/storage_backend/storage_manager.py:1329-1339`
  - 区分同步查找/同步取回、同步查找/异步取回、异步查找/异步取回三类后端；
- `lmcache/v1/cache_engine.py:780-925`
  - 取回完成后统一调用 GPU connector 将 KV 搬入 GPU。

本项目借鉴：SSD 命中不强制把整份数据写入 L2；L2 是可选缓存/溢出层，SSD→GPU 可以有独立路径。

### 9.4 业界对本项目的边界

已找到成熟先例：

- 三层缓存的逻辑组织；
- L3 预取的 best-effort/wait/timeout；
- 请求等待远端 KV；
- 读取完成后搬入 GPU；
- 异步写回与读取路径分离。

尚未找到可以直接照抄的“Qwen3.5 混合模型每个 GPU 页被驱逐后，连同线性状态和 DFlash 状态一起逐页直接写 SSD”的完整实现。因此本方案复用现有完整 checkpoint writer，不新增单页 SSD writer；只改请求恢复、层级账本、L2 配置和可观测性。

## 10. 本轮自审结论

### 已验证

- 方案文件已写入当前仓库，未覆盖同名文件；
- 方案引用了当前 `master@7541ce14`、当前库 SHA256、当前 SSD 日志和源码行号；
- 现有 4 worker + 单 store actor 的 SSD 写入结构被列为保护对象；
- “无推理时 4 线程满载”已列为后置独立问题，并明确标注本轮未重新采样；
- 业界引用来自本机固定源码/文档副本并记录了提交指纹。

### 未执行

- 未修改产品源码；
- 未修改启动参数；
- 未构建；
- 未启动/重启/停止服务；
- 未运行测试或实机验证；
- 未提交 Git commit。

下一步只有在单独获得实现授权后，才进入阶段 A-D；实现时必须先用 T0/T1 验证，再进行唯一一次真实配置验收。

## 11. 用户体验 P0 门槛（实现和验收不可绕过）

当前修复的首要目标是保持用户可用性。以下任一项失败，都不得继续进入下一阶段，也不得称为完成：

- SSD 写入速度不得因恢复改动下降；
- SSD 读取速度不得因层级判断或日志改动下降；
- 请求延迟不得因为没有 SSD 命中而增加无意义等待；
- 明确 SSD 命中时，等待时间必须有界，不能死等或让 CPU 空转；
- 命中请求的总延迟必须与修复前基线对比，不能只看 `cached_tokens`；
- 输出文本、token ids 和模型状态必须保持正确；
- `write_skipped`、`degraded`、悬空引用、损坏 checkpoint、死锁和 drain timeout 必须为零；
- 现有 4 个模型侧 SSD worker、唯一 store actor、D2H/哈希/组批并行结构不得被无关改动改变；
- 无推理空闲时的约 4 线程高 CPU 问题不得被本轮修复放大；该问题在缓存修复读写回归通过后单独排查。

### P0 验收数据

每次对比必须同时记录：

- 写入：检查点产生速率、后台完成速率、写入字节数、单检查点耗时、P95/P99、丢点数；
- 读取：读取字节数、读取耗时、MiB/s、GPU 恢复耗时、总恢复耗时；
- 请求：冷计算、L1 命中、L2 命中、SSD 命中、SSD miss 的端到端延迟；
- 资源：GPU 利用率、GPU 显存、主机内存、写 worker 数、CPU 线程利用率；
- 正确性：输出文本、token ids、恢复 token 数、checkpoint 审计结果。

“命中”必须由请求实际采用的恢复结果证明；后台 `loaded` 或 `prefetch ready` 单独出现不能作为命中证据。

### 停止和回退

- 任一 P0 门槛失败：立即停止该阶段，不继续补跑其他无关场景；
- 先保存失败日志和真实 PID/资源状态，再回退到阶段前 Git 提交；
- 同一失败原因连续两次没有新诊断，停止并汇报；
- 当前基线提交 `7541ce1429a8c9c9a38afe559b4b95576f1630ea` 与阶段方案提交 `0ac6b7f4a9bca91e8e97038133fa95f740984080` 保留为回退锚点。
