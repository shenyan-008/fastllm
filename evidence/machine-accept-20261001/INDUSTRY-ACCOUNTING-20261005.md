# 业界「多层 KV 记账」成熟方案 —— 一手核对（2026-10-05）

> **性质**：只读调研记录（R4 落盘纪律）。**不批准任何实现**，不动产品代码。
> **回答的问题**：用户问「关于记账方面业界的成熟方案是什么」。
> **核对纪律**：每条结论附「文件:行号 + 原文摘录」。凡全称否定（"某框架不做 X"）必须写明查了哪些文件才敢下结论。
> **本地可核的一手源**：`/mnt/nvme/LLM/0925/sglang`（git `f03a183719c9e7fb2bd528ed5c7e3b627d9df92d`，branch `main`，commit date 2026-10-01 08:53:31 -0700）。

---

## 0. 一句话结论

业界成熟方案是「**一本账 + 三层数据**」，但**三种账本形态不同**：

| 形态 | 代表 | 账本是什么 | 层标记怎么记 | L3 元数据怎么管 |
|---|---|---|---|---|
| **A. 单树 + 每节点多值** | **SGLang HiCache（`UnifiedRadixCache`）** | **一棵 radix 树** | 每个节点在同一结构体里同时挂 `value`(device) 与 `host_value`(host)；L3 不入账 | **实时问后端**（`batch_exists`），**不持续同步** |
| **B. 单池 + 块哈希表** | vLLM（见 §2） | block 池的一张 hash→block 表 | 无层标记（只有 CPU offload 为可选外挂） | 外部 connector |
| **C. 多级池 + 组件树** | LMCache / Dynamo KVBM（见 §3） | 见各自章节 | 见各自章节 | 见各自章节 |

**我们（fastllm）落在哪**：见 §4 —— **两本账、两层数据、零层标记**。

---

## 1. SGLang HiCache（本地源码逐行核对，最高置信度）

### 1.1 三层定义与作用域（官方文档原文）

`/mnt/nvme/LLM/0925/sglang/docs/docs/advanced_features/hicache_design.mdx`

- `:12` 原文：*"Inspired by the classic three-level cache design of modern CPUs, HiCache organizes GPU memory as **L1**, host memory as **L2**, and distributed storage as **L3**."*
- `:25-29` 作用域表原文：L1 = GPU memory (HBM)，scope = one inference instance，shared? **No**；L2 = Host memory (CPU DRAM)，**"One inference instance, on its own node"**，shared? **No**；L3 = storage backend，**"Only if the backend is set up for it"**。
- `:61` 原文：*"**L2 is node-local and instance-private.** It is host memory owned by one inference instance's process, so two instances never read each other's L2, not even two instances on the same node. A KV cache produced by instance 0 becomes visible to instance 1 only after it reaches L3."*

### 1.2 ★ 账本本体：`UnifiedTreeNode`（这就是「一本账」）

`sglang/python/sglang/srt/mem_cache/unified_cache/unified_tree_core.py`

- `:111-124` 节点定义（原文节选）：
  ```python
  class UnifiedTreeNode:
      def __init__(self, tree_components: tuple[ComponentType, ...], priority: int = 0):
          self.children: dict[Any, UnifiedTreeNode] = {}
          self.parent: UnifiedTreeNode | None = None
          self.key: Optional[RadixKey] = None
          self.component_types = tree_components
          # list indexed by ComponentType (int enum 0..N-1)
          self.component_data: list[ComponentData] = [
              ComponentData() for _ in range(_NUM_COMPONENT_TYPES)
          ]
          ...
          self.hash_value = None
          self.external_cache_stored = False
  ```
- `:162-172` **层状态就在同一节点上**（原文）：
  ```python
  @property
  def backuped(self) -> bool:
      """Tree-level: Full KV present on host."""
      return self.component_data[ComponentType.FULL].host_value is not None

  @property
  def evicted(self) -> bool:
      """Tree-level: Full KV not on device (non-root with value=None)."""
      return (self.parent is not None
              and self.component_data[ComponentType.FULL].value is None)
  ```

**⇒ 「这段 KV 住在哪一层」= 读同一个节点的两个字段**：`value is not None` ⇒ 在 L1；`host_value is not None` ⇒ 在 L2。**一棵树、一条记录、两个层字段**，不是两本账。

### 1.3 每节点的层载体：`ComponentData`

`sglang/python/sglang/srt/mem_cache/unified_cache/components/base.py:48-55`（原文）：
```python
class ComponentData:
    value: Optional[torch.Tensor] = None          # L1 设备侧
    lock_ref: int = 0
    metadata: dict[str, Any] = dataclasses.field(default_factory=dict)
    host_value: Optional[torch.Tensor] = None     # L2 主机侧
    host_lock_ref: int = 0
    session_ref: int = 0
    session_ids: Optional[set[str]] = None
```
`:58-63` 淘汰的层选择用位标志（原文）：
```python
class EvictLayer(IntFlag):
    DEVICE = 1
    HOST = 2
    ALL = DEVICE | HOST
```

### 1.4 账本里的"多组件"维度（比"三层"更细）

`.../unified_cache/component_type.py:6-13`：`ComponentType(int, Enum)` = `FULL=0, SWA=1, MAMBA=2, C128=3, AUXILIARY_SWA=4`。
**⇒ 他们的"一本账"不只记三层，还按 KV 种类（Full / 滑窗 / Mamba / 压缩）分账，每节点每组件各有一份 `ComponentData`。**

### 1.5 查询路径（本地匹配 → 逐层返回长度）

- `.../unified_radix_cache.py:552-568` `match_prefix()`：先 session 匹配 → `self.tree_core.match_prefix(params)` → 应用 walk 产生的 action → 各组件 `finalize_match_result_in_cache`。
- `.../unified_cache/unified_tree_core.py:847-903` `_match_prefix_helper` 原文注释说明了层分离匹配：
  ```
  # Non-HiCache mode has only device-resident matches, so the scheduler
  # device anchor follows the best match. In HiCache mode, host-backed
  # nodes can also match, so we separately track the best device-resident
  # match for scheduler prefix indices and locking.
  ```
  `:870` `separate_device_match = self.enable_hicache`；`:900-902` 设备校验器单独判定 `best_match_device_node`。
- `:908-909` **死节点剪枝**（层状态的直接用途）原文：
  ```python
  # HiCache: dead node (evicted + not backuped) — stop traversal
  if child.evicted and not child.backuped:
      break
  ```
- **返回结构带"到哪一层"的长度**：`.../mem_cache/base_prefix_cache.py:256-281` `MatchResult` 原文注释：
  *"device_indices: Indices of the KV cache on the device matched by common prefix."* /
  *"last_host_node: The last TreeNode on the host that was matched. ... Reserved for L3 storage prefetch anchoring; L2 load_back uses `best_match_node` instead."* /
  *"host_hit_length: Number of Full-KV tokens that hit on host (CPU) and need to be loaded back to device."*
  **⇒ 一次匹配同时给出 `device_indices`（L1 命中）与 `host_hit_length`（L2 命中），这就是"先查本地 L1+L2"的接口形态。**

### 1.6 L3：**不入账，实时问**（这是业界原文里最反直觉的一条）

`hicache_design.mdx:71` 原文：
> *"HiRadixTree extends this idea: each node corresponds to the KV cache of a span of consecutive tokens and records where that KV cache is stored—whether in local GPU memory, CPU memory, L3 storage, or multiple of these tiers. **If stored locally, HiRadixTree maintains precise metadata, including the exact storage address. However, to reduce overhead, HiRadixTree does not store or continuously synchronize metadata for L3 KV cache. Instead, when accessing L3 data, it queries the backend in real time to retrieve the necessary metadata**, such as whether the data exists and on which server and location it resides."*

源码印证（`.../mem_cache/hicache_storage.py`）：
- `:170-172` `class HiCacheStorage(ABC)` 文档串：*"provides a generic key-value interface for storing and retrieving KV cache."*
- `:329-340` `batch_exists(keys, extra_info) -> int` 文档串原文：*"Check if the keys exist in the storage. return the number of consecutive existing keys from the start."* ← **每次命中判定都问后端**。
- **唯一的 L3 元数据缓存是可选的、默认关闭、且只缓存"文件存在性"**：`:349-379` `MetadataCache`（key → 单调时间戳，TTL 过期）；`:416-435` 由 `extra_config.enable_metadata_cache` 或 env `SGLANG_HICACHE_FILE_BACKEND_ENABLE_METADATA_CACHE` 控制；`:777` 该 env 默认 `EnvBool(False)`；`:779` TTL 默认 `5.0` s；打开时 `:433` 会 `_scan_existing_files_to_metadata_cache()`（启动扫盘）。
  **⇒ 默认配置下连这个缓存都不开；它是延迟优化，不是账本。**

### 1.7 预取门槛与写回策略（记账的上层策略）

- 门槛默认 **256 token**：`hicache_design.mdx:96` 原文：*"If the length of hit cache in L3 exceeds a threshold (default: 256 tokens, configurable), a prefetch operation is triggered."* 源码 `.../managers/cache_controller.py:297`、`:523` `prefetch_threshold: int = 256`；`:571` `self.prefetch_threshold = max(prefetch_threshold, self.page_size)`。
- 预取终止策略三档：`best_effort` / `wait_complete` / `timeout`（`hicache_design.mdx:98-103`；timeout 公式 `:113-118`）。
- 写回三档：`write_through` / `write_through_selective` / `write_back`（`:124-128`）。
- 文档 `:153` 的隐藏收益：*"**Compute-Transfer Overlap**: During the prefill phase, when transferring data from CPU to GPU, HiCache overlaps layers by concurrently loading the KV cache of layer N+1 while computing layer N. This effectively hides data transfer latency."* ← **这正是"把恢复搬出请求路径"的业界做法**，与我们路 A（B2/P7）同题。

---

## 2. vLLM（本地源码逐行核对；git `08e03df94028d5e7cff96bf569459d8d2b926d9e`，2026-10-01 11:32:25 -0500）

### 2.1 vLLM 的"层"不是 L1/L2/L3，而是 **Medium × Locality 两个轴**

`vllm/v1/kv_offload/base.py`：
- `:46-49` 原文：
  ```python
  class Medium(Enum):
      """Storage medium of an offloading tier."""
      CPU = "CPU"
      STORAGE = "STORAGE"
  ```
- `:53-56` 原文：
  ```python
  class Locality(Enum):
      """Locality of a tier's storage relative to the publishing instance."""
      LOCAL = "LOCAL"
      REMOTE = "REMOTE"
  ```
- `:60-70` `TierMatcher(medium, locality)`：`matches()` 做两个轴的匹配。
- `:73-87` `TierFilter`：`「Per-request filter controlling which tiers participate.」` + `TierFilter.ALL = TierFilter(matchers=(TierMatcher(),))`（空 matcher = 全通过）。
- `:90-100` `ReqContext.load_tier_filter: TierFilter = TierFilter.ALL` —— **每个请求可以带一个层过滤器**。

**⇒ vLLM 的"层标记"是 `(medium, locality)` 二维标签，比 SGLang 的 L1/L2/L3 更有表达力（能表达"远端 CPU"、"远端存储"）。**

### 2.2 账本拆成两处：GPU 侧一张哈希表 + 每个 tier 一个 manager

- **GPU 侧（L1）**：`vllm/v1/core/block_pool.py`
  - `:35-45` `class BlockHashToBlockMap` 文档串原文：*"Cache of blocks that are used for prefix caching. It caches blocks from hash directly to a block or multiple blocks (i.e. {block_hash: KVCacheBlocks})"*。
  - `:181` `self.cached_block_hash_to_block: BlockHashToBlockMap = BlockHashToBlockMap()`；`:182` `self.cached_block_hashes_by_block: dict[int, set[BlockHashWithGroupId]] = {}`。
  - **节点结构里没有层标记**：它只映射 hash → GPU block；block 出 GPU 就靠 `ref_cnt`/`free_block_queue` 淘汰（`:178-180`）。
- **L2/L3 侧（每个 tier 一个 manager）**：`vllm/v1/kv_offload/`
  - `base.py:234-300` `class OffloadingManager(ABC)` 原文接口：`lookup(key, req_context) -> LookupResult`（*"Checks whether a single block is offloaded and ready to be read."*，返回 `HIT / MISS / HIT_PENDING / RETRY`）、`prepare_load`、`touch`（*"Mark the given blocks as recently used. This could in practice mean moving them to the end of an LRU list."*）、`complete_load`、`prepare_store`。
  - 实现按 medium 分目录：`cpu/manager.py`（`class CPUOffloadingManager(OffloadingManager)` `:46`）、`tiering/fs/manager.py`、`tiering/obj/manager.py`、`tiering/kvcr/manager.py`、`tiering/p2p/manager.py`。
  - **CPU tier 的策略是独立可换的**：`cpu/policies/lru.py`、`cpu/policies/arc.py`。

### 2.3 ★ 多层的"编排者"：`TieringOffloadingManager`（vLLM 对"一本账"的答案）

`vllm/v1/kv_offload/tiering/manager.py:1-20` **模块 docstring 原文**（这是全篇最值钱的一段）：
```
"""TieringOffloadingManager: Multi-tier KV cache offloading orchestrator.

This manager coordinates between a CPU primary tier (with direct GPU access)
and zero or more secondary tiers (Storage, Network, etc.) to provide
hierarchical KV cache offloading.

Key Design Principles:
1. Always offload to all tiers — When a chunk is stored to the primary tier,
   it is cascaded to ALL secondary tiers
2. Primary tier is the gateway — Secondary tiers cannot access GPU memory
   directly; all data flows through the CPU primary tier
3. Staged promotion — Chunks in secondary tiers must be promoted to the
   primary tier before GPU can access them
4. Transparent retry mechanism — Return None from lookup() to signal
   "data is being promoted, try later"
5. ref_cnt as eviction protection — primary.prepare_read() increments ref_cnt,
   protecting chunks from eviction until complete_read() is called
"""
```
- `:383-410` `lookup()` 的 **Algorithm 原文**：
  ```
  1. Process any completed async jobs first.
  2. Query primary tier — short-circuit on hit or in-flight.
  3. On primary miss, query secondary tiers — stop on first
     hit and initiate promotion.
  ```
  **⇒ 查询顺序 = 本地主层优先、未命中才问次级层；与 SGLang "先本地 L1+L2、再 L3"同构，但 vLLM 把"本地"落在 CPU 主层当网关。**
- `:275` `_complete_promotion`、`:467` `_initiate_promotion`、`:652` `_cascade_existing_chunks_to_request_level_tiers` —— 晋升/级联是一等公民。
- `:128` `CPUPrimaryTierOffloadingManager.get_kv_memoryview()` —— CPU 主层是可直接被 GPU 访问的 pinned/共享内存区（`cpu/shared_offload_region.py`）。

### 2.4 vLLM 与「一本账」的关系（判定）

- **GPU 侧**：一张 hash→block 表（`:181`），**无层标记**。
- **CPU/存储侧**：每个 tier 一个独立 manager、各自持有自己的索引与 LRU/ARC 策略；跨 tier 的一致性由 `TieringOffloadingManager` **在查询时编排**，而不是"一条记录上写三个层字段"。
- **⇒ 判定：vLLM 不是 SGLang 式的"单树 + 每节点层字段"一本账，而是"L1 一张哈希表 + 每层一个 manager + 一个编排器（查询时逐层问）"。** 它与 SGLang 的**共同点**是：**L3 元数据不集中持久化，靠实时查询**（`lookup()` 逐层问）。
- **对我方最有参考价值的两点**：① `Medium × Locality` 的**显式层标签**（比隐式 `pageId==-1` 可读得多）；② **`TierFilter` 让"哪些层参与"成为请求级参数**。

### 2.5 vLLM 子代理复核补充（同版本，只读；用于加固/更正 §2.1–2.4）

- **vLLM 不用 "L1/L2/L3" 这套标签**：对 `docs/` 全部 `.md`/`.rst` 与 `vllm/v1/kv_offload/` 检索 `\bL[123]\b` **无相关命中**（唯一命中是打包的 mapbox JS）。代码术语只有 primary tier / secondary tiers / hierarchical。
- **官方文档权威描述**：`vllm/docs/features/kv_offloading_usage.md:3` 原文 *"offloading completed KV blocks to slower but larger tiers (CPU host memory, plus optional secondary tiers)"*；`:10-15` 原文 *"Only the CPU primary tier has direct GPU access. Secondary tiers cannot read from or write to GPU memory; all GPU↔secondary transfers are staged through the CPU primary tier."*；`:74` 原文 *"The list is ordered: tier 0 is consulted before tier 1, and so on."*
- **`Medium`/`Locality` 只出现在三处**：事件（`kv_offload/base.py:164-173` `OffloadingEvent.medium/locality`）、类属性（`tiering/base.py:143` `medium: ClassVar[...]`）、请求过滤器（`base.py:73-86`）。**不在 per-block 账本条目里**——`KVCacheBlock`（`kv_cache_utils.py:177-201`）与 `ChunkStatus`（`cpu/policies/base.py:25-45`）都**没有** medium/tier 字段。
- **vLLM 第一方代码自认"应该做一本账"**：`vllm/v1/simple_kv_offload/manager.py:392-393` 原文 TODO：
  `# TODO(yifan): this API now only matches the suffix part of the prefix cache. A more general API should scan blocks in both GPU and CPU block pool in a single pass.`
  **⇒ 连 vLLM 自己都把"单遍扫描 GPU+CPU 两个池"列为未完成的 TODO。** 这反过来证明：SGLang 那种"单树带层字段"在工业级框架里**也不是普遍实现**。
- **SimpleCPUOffload 的 CPU 层是"同一账本类实例化两份"**：`simple_kv_offload/manager.py:225` `self.cpu_block_pool: BlockPool = self.cpu_coordinator.block_pool`；`:279-283` 原文 *"Derive a CPU KVCacheConfig from the GPU config. Same kv_cache_groups, num_blocks scaled by CPU/GPU memory ratio."*
- **存储层（fs tier）没有淘汰、没有账本条目**：对 `vllm/v1/kv_offload/` 全目录检索 `def evict|evict\(|capacity|max_size|max_bytes|LRU|lru`，`tiering/fs/` **零命中**；文档 `kv_offloading_usage.md:358` 原文 *"old ones are orphaned but harmless. Delete them to reclaim disk."*
- **正确确认**：`CPUOffloadingConnector` 在 vLLM 本版本**不存在**（实名为 `CPUOffloadingSpec` / `CPUOffloadingManager` / `SimpleCPUOffloadConnector`）；`class CacheEngine` 在本版本**不存在**（v0 已移除）。

---

## 2b. 我方 v4 存储对象的实测口径（2026-10-05，只读查真 store 的 catalog.sqlite3）

**目的是给"补 L2 的字节预算"一个实测锚点，避免用推算。**

来源：`build-rewrite/t0-load-split/store/v4/catalog.sqlite3`（项目内副本，只读打开，未写）。

| 事实 | 值 | 证据 |
|---|---|---|
| `objects` 表结构 | `objects(hash TEXT PRIMARY KEY, kind INTEGER, bytes INTEGER, offset INTEGER)` | `sqlite_master` |
| `kObjectData = 1`（**KV 载荷**） | 10,258 条、合计 **27,216,572,416 B = 25.35 GiB** | `SELECT kind,COUNT(*),SUM(bytes) ... GROUP BY kind` |
| `kObjectBlock = 5`（**不是 KV 载荷**） | 992 条、合计 45,316,839 B；**单条恒 45,879 B**（对应 256 token/块） | 同上 + `SELECT DISTINCT bytes` |
| `kObjectStateNode = 4` | 156 条、合计 2,220,562 B（单条 ≈13.8–14.4 KB） | 同上 |
| **`kObjectData` 的尺寸谱** | 1.00 MiB × 7905、8.00 MiB × 2049、3.75 MiB × 156、7.98 MiB × 118 …（固定尺寸为主） | `SELECT bytes,COUNT(*) ... WHERE kind=1 GROUP BY bytes` |
| **一个 16000-token 检查点新增的对象序列** | `… kind1 ×7, kind5 ×6, kind4 ×1` ⇒ 12 个对象 / 33,846,576 B | `objects` 按 `rowid` 倒序 |
| 块对象为什么只有 45 KB | `disk_prefix_cache.cpp:3273-3279`：块对象存的是 `block.dump_compact()` **JSON 清单**（内含指向 KV 载荷的 sha256 引用）；块内 KV 真身在 `kObjectData` | 源码 |
| **实测 KV 增量** | 最后一个检查点（`length=16000`，`block_count=63`，`chained_tokens=16000`）新增 **12 个对象 / 33,846,576 B = 32.28 MiB** ⇒ **2115.4 B/token** | `objects` 按 `rowid` 倒序累计 + `checkpoints` 的 `chained_tokens` |
| 预算外推 | 27 GiB 主机预算 ≈ 13.7 M token 的 L2 KV 副本；2 GiB ≈ 1.0 M token | 由上一行除得（**外推，非实测**） |

**口径警告（必须随数字一起引用）**：先前我按 `head_dim 256 × num_key_value_heads 4 × 16 full 层 × 2` 推得"32 KiB/token、8 MiB/256 token"，与实测 `kObjectBlock=45,879 B` 相差 183×。**该推算口径已被实测推翻**（`kObjectBlock` 只是清单；而 `kObjectData` 的 1 MiB / 8 MiB 两种固定尺寸也与逐 token 线性模型不符，疑为按层/按 bundle 打包）。**⇒ 一切预算必须以"新增对象字节 ÷ chained_tokens"实测为准，禁止再用上述理论式。**

---

## 3. LMCache / NVIDIA Dynamo KVBM（只读子代理核对；源已 pin）

**源**：LMCache `dev` @ `3efdd261c4ff37194031f64ea6deee42ff9379a0`；Dynamo `main` @ `d39d11afe3317ff29b8271646ad906b36a757c93`。

### 3.1 LMCache：官方是**两层**，而且它的 "L1" 不是 GPU

- `docs/source/mp/l2_storage/index.rst:4-13` 原文：*"LMCache multiprocess mode supports a two-tier storage architecture: **L1 (fast tier)** — CPU memory by default, or an NVMe slab via GPUDirect Storage (cuFile) when `--gds-l1-path` is set, managed by the L1 Manager. All KV cache chunks live here during active use. **L2 (persistent)** — Durable storage backends (NIXL-based or plain file-system/raw-block)."*
- 代码枚举 `lmcache/v1/distributed/api.py:72-95`：`class Tier(str, enum.Enum): L1="l1"; L2="l2"; ALL="all"`；`class L1BackendType: DRAM="dram"; DEVDAX="devdax"; GDS="gds"`。
- **⇒ LMCache 的层标签是"角色"（本地 / 持久），不是"介质"**：它的 L1 本身可以是盘（GDS）。**它完全不记 GPU 显存**（GPU KV 归推理引擎管）。
- **⚠️ 对 `DESIGN-UNIFIED-LEDGER-20261005.md` 的影响**：把"业界 = GPU L1 / 主机 L2 / SSD L3"当**四家通用词汇**是错的；该词汇**只属于 SGLang**。

**账本有两种形态：**
- **(a) 进程内模式（官方标记为 deprecated）：没有全局索引。** 层身份 = `StorageManager.storage_backends: OrderedDict[str, StorageBackendInterface]` 里的**后端名**（`storage_manager.py:245`）；每个后端各自一本字典：`LocalCPUBackend.hot_cache`（`local_cpu_backend.py:63`）、`LocalDiskBackend.dict`（`local_disk_backend.py:135`）、`NixlStorageBackend.key_dict`（`nixl_storage_backend.py:1074`）、`GdsBackend.hot_cache`（`gds_backend.py:365`）。
  **更正**：`_key_to_memory` 在该 commit **不存在**；等价物是 `hot_cache`。
- **(b) 多进程模式（当前形态）：有一本 fleet-wide `KeyDirectory`** —— `ObjectKey → _KeyRecord{placements: list[Placement]}`，`Placement` 带 `instance_id / incarnation / tier / backend / size_bytes / shared`（`mp_coordinator/views/key_directory.py:66-129`，`__init__` 在 `:157`）；另有每服务器 `L1Manager._objects: dict[ObjectKey, L1ObjectState]` + `_staging`（`distributed/l1_manager.py:186-192`）。
  **⇒ 这本 `KeyDirectory` 是四家里唯一的"跨层 + 跨实例"总账。**

**拼接（clamp）方式 = 逐后端前缀 splice**：`StorageManager.batched_contains` 按后端列表顺序走，取每个后端能供的**最长前缀**，记 `block_mapping[backend_name] = keys[:hit_chunks]`，然后 `keys = keys[hit_chunks:]` 继续（`storage_manager.py:995-1010`；单后端前缀截断 `abstract_backend.py:272-293`）。MP 模式则返回两张**不相交位图** `l1_hit_cells` / `l2_hit_cells`（并集 `hit_cells`）（`docs/design/v1/distributed/storage_manager.md:39,51-55`）。

### 3.2 NVIDIA Dynamo KVBM：**G1/G2/G3/G4 四层**，一本共享注册表 + 按层在场计数

- 层枚举 `lib/kvbm-logical/src/lib.rs:91-102`：`enum LogicalLayoutHandle { G1 /*GPU/Device*/, G2 /*CPU/Host*/, G3 /*Disk Storage*/, G4 /*external service*/ }`。
- 官方架构文档 `lib/kvbm-engine/docs/architecture.md:11-16` 原文表：`G1 GPU HBM ~ns` / `G2 Pinned DRAM ~us` / `G3 NVMe/SSD ~ms` / `G4 S3/MinIO ~100ms`。
- `lib/kvbm-engine/src/offload/engine.rs:467-469` 原文：*"**G1 is externally owned (vLLM GPU cache), so no G1 manager needed.**"*；leader 持有 `BlockManager<G2>` + 可选 `BlockManager<G3>`（`kvbm-engine/docs/leader.md:27-31`）。
- **账本 = "一个共享哈希索引 + 每层各自权威的库存"**：
  - 共享 `BlockRegistry`（同一个 `Arc` 传给 G2/G3 两个 manager，如 `lib/kvbm-engine/bin/bench_engine.rs:506-521`）：`prt: Arc<PositionalRadixTree<Weak<BlockRegistrationHandleInner>>>`（`kvbm-logical/src/registry/mod.rs:110`）；
  - 每个句柄带**按层的引用计数在场标记**：`presence_markers: HashMap<TypeId, u32>`（`registry/attachments.rs:60-64`；`mark_present`/`mark_absent` `registry/handle.rs:128-151`；`has_block::<T>` `:165`）；
  - 权威状态仍在每层：`BlockStore<T>` = *"Single-mutex block store: unified bookkeeping for the reset, active, and inactive pools"*，含 `slots` / `free` / `inactive: Box<dyn InactiveIndex>` / `active_by_hash: SeqHashMap<BlockId>`（`pools/store.rs:4-19,186-197`），槽状态机 `Reset | Mutable | Staged | Primary | Duplicate | Inactive`（`pools/store.rs:110-152`）。
- **淘汰有可插拔后端**：`LruBackend`（`pop_lru()`，`backends/lru_backend.rs:15-75`）、`MultiLruBackend`（4 级 TinyLFU `[cold,warm,hot,very_hot]`，`backends/multi_lru_backend.rs:20-75`）、`LineageBackend`（*"evicts only from leaves"* 前缀树叶子优先，`backends/lineage/mod.rs:4-35`）。
- **拼接方式 = 先做"层无关并集"，再按**原始序列**的"首个空洞"截断**：`InitiatorSession.apply_find_policy` 把 local G2 / local G3 / remote G2 / remote G3 / G4-won 的哈希并进一个 `matched_hashes` 集合，然后沿 `sequence_hashes` 数 `keep_count` 直到第一个空洞，截成 `sequence_hashes[..keep_count]`（`lib/kvbm-engine/src/leader/session/initiator.rs:509-573`）。

### 3.3 两个已知易错点（本子代理复核确认）

- **LMCache 上游默认分支是 `dev`**：GitHub API `default_branch == "dev"`；`GET /branches/main` **301 重定向到 `main-deprecate`**；115 个分支里**没有**名字正好是 `main` 的。
- **RawBlock checkpoint 恢复确实做全量逐条 slot-header 审计**（`storage_backend/raw_block/core.py:2519-2552` `_validate_loaded_entries()`，`_is_stale_header` `:2674-2693`，从 `_apply_loaded_state` `:2474` 调用）；**GDS 启动只读每个 key 的 4096 字节元数据文件**并重建 `hot_cache`（`gds_backend.py:50 _METADATA_MAX_SIZE = 4096`、`_read_metadata_info` `:461-490`、`_scan_metadata` `:387-415`）。**二者都是"存储审计 / 账本重建"，不是"分层记账"**——勿混。

### 3.4 四家对照总表（合并 §1–§3）

| 家 | 层词汇 | 账本形态 | 一本账? | 层标记在哪 |
|---|---|---|---|---|
| SGLang | L1/L2/L3（GPU/主机/存储） | 单树 `UnifiedTreeNode`，同记录挂 `value`+`host_value`；L3 实时问 | ✅ | **per-node 字段** |
| vLLM | GPU / CPU primary / secondary；`Medium{CPU,STORAGE} × Locality{LOCAL,REMOTE}` | 4 类结构（GPU hash 表 / CPU chunks / fs 文件名 / 各 manager 状态） | ❌ | **只在事件、类属性、请求过滤器**（不在 per-block 条目） |
| LMCache | L1 fast / L2 persistent（**不记 GPU**） | 进程内=每后端一本字典；MP=`KeyDirectory{placements[]}` | ⚠️ | 进程内=后端名；MP=`Placement.tier/backend` |
| KVBM | **G1/G2/G3/G4** | 共享 `BlockRegistry`（radix 索引）+ 每层 `BlockStore` + 句柄 `presence_markers<TierId,u32>` | ⚠️ 半本 | **per-handle 按层在场计数** |

**共同点（可放心照抄）**：① L3/持久层元数据不集中持久化、靠实时查询；② 查询顺序＝本层优先、逐层下探、首个命中即止；③ 淘汰可按层选择。
**分歧（不可照抄）**：层词汇、账本粒度（单记录多字段 vs 每层一本 vs 共享注册表＋在场计数）。

### 3.5 补充一手细节（子代理完整报告；只收有原文的项）

**SGLang 侧**（本地 `f03a1837`）：
- **它把"三段前缀"显式算出来**：`python/sglang/srt/managers/schedule_batch.py:223-257` 的 `split_cached_prefix_by_tier(prefix_len, host_hit_len, storage_hit_len, storage_hit_start, ...) -> (device, host, storage)`，含 `storage_in_host` 去重。`schedule_batch.py:1452-1458` host 物化 `min(host_hit_length, host_loaded_length)`；`schedule_policy.py:1412-1418` load-back 全有或全无。
- **L3 淘汰有独立 file LRU**，并通过 `on_evict` 清掉后端的正向存在缓存：`hicache_storage.py:443-452`、`storage/file/lru_file_evictor.py:344-352`、`MetadataCache`（`hicache_storage.py:349-374`）。
- **`StorageExistenceCache` 自述"advisory, not authoritative"**（`buffer_mode/storage_existence_cache.py:8`）且**仅 buffer_only 模式**启用 ⇒ 不能算 L3 账本。
- **host/device 共用同一套淘汰策略**：`evict_policy.py:16-38` 列出 `LRU/LFU/FIFO/MRU/FILO/Priority/SLRU/TLRU`；device 与 host 均用同一策略（`components/full.py:194-202`/`:240-253`）。

**LMCache 侧**（`dev` @ `3efdd261`）：
- **MP 模式命中返回两张互斥位图** `l1_hit_cells` / `l2_hit_cells`，并集为 `hit_cells`（`docs/design/v1/distributed/storage_manager.md:39,51-55`）；`FetchingPolicy="prefix"` 取每行都能提供的最长前缀（`:36`）。
- **经典模式的层内夹取**（`storage_backend/abstract_backend.py:272-293`）与**跨层前缀切片续接**（`storage_manager.py:995-1010`）原文已录；另有 layerwise 特例：一个 key **整层必须在同一个 backend** 才算命中（`cache_engine.py:1232-1234` "Only all layers are hit and hit in one location"）。
- **淘汰与账本在同一锁内联动**：`local_cpu_backend.py:696-709`、`:834-840`；磁盘层自带字节水位淘汰 `local_disk_backend.py:405-421`。
- **MP 模式的淘汰可"降级而非丢弃"**：`distributed/internal_api.py:162-183` `class EvictionDestination: DISCARD / L2_CACHE`。
- 已确认 `_key_to_memory` 在该 commit **零命中**（等价物是 `hot_cache`）。

**KVBM 侧**（`main` @ `d39d11af`）：
- **跨层共享索引 + 权威在每层**：`kvbm-logical/src/registry/mod.rs:110` `prt: Arc<PositionalRadixTree<Weak<BlockRegistrationHandleInner>>>`（同一个 `Arc` 交给 G2、G3 两个 manager）；`pools/store.rs:4-19` 每层一个 `BlockStore<T>` = *"unified bookkeeping"*，`:17-19` 原文 *"Active-pool lookup, slot transitions, and resurrection all happen under one lock, so no across-lock gap can leave a hash unreachable from both the active and inactive pool at the same time."*
- **层标记是"每层引用计数"**：`registry/attachments.rs:60-64` `presence_markers: HashMap<TypeId, u32>`；`registry/handle.rs:153-174` `has_block::<T>` 文档原文自述这是 *"a **refcounted shadow** of authoritative `BlockStore<T>` state, **not a linearizable snapshot**"* ⇒ **KVBM 自己承认这不是强一致的一本账**。
- **夹取 = 全层并集 → 按原始序列"第一个洞"截断**：`leader/session/initiator.rs:509-573`（`apply_find_policy`，`keep_count` 逐位计数直到第一个空洞，`sequence_hashes[..keep_count]`）。
- **淘汰后端可插拔**：`manager/builder.rs:55-72` `InactiveBackendConfig { HashMap(FIFO reuse), Lru, MultiLru{frequency_thresholds}, Lineage{eviction} }`；`MultiLru` 默认阈值 `[3,8,15]`（4 级：cold/warm/hot/very hot，`builder.rs:213-227`）；`Lineage` 只淘汰前缀树叶子（`pools/inactive/backends/lineage/mod.rs:4-35`）。
- **G1 无 manager**：`kvbm-engine/src/offload/engine.rs:467-469` 原文 *"G1 is externally owned (vLLM GPU cache), so no G1 manager needed."*

**⇒ 3.5 小结**：SGLang 是唯一"**一条记录挂多层字段 + 显式三段拆分**"的实现；KVBM 是"**共享弱一致索引 + 每层权威 + 按层在场计数**"；LMCache 是"**分模式**"（经典每后端一本 / MP 一本 fleet 总目录）；vLLM 是"**每层一本 + 查询时编排**"。**四家没有两家一样** ⇒ `一本账＋三层数据` 是 SGLang 的口径，不是行业统一标准。

---

## 4. 我方（fastllm）对照 —— 为什么是「两本账 + 两层数据 + 零层标记」

### 4.1 我们的页池节点**有位置记录，但没有层标记**

`/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/include/fastllm.h:704-711`（原文）：
```cpp
struct CacheTrieNode {
    int pageId = -1;
    long long timestamp = 0;
    std::string extraKey; // Full media/position identity; empty for text.
    std::unordered_map<uint64_t, CacheTrieNode*> children;
    CacheTrieNode *parent = nullptr;
    uint64_t edgeHash = 0;
};
```
- `pageId = -1` 是"这一页**不在显存**"的隐式表示（见 `src/fastllm.cpp:6193` `if (child->pageId == -1) {` 与 `:6199` `if (this->pageTimestamp[child->pageId] != child->timestamp) {`）。
- **对比 SGLang**：他们有 `value`(L1) + `host_value`(L2) 两个显式字段 + `backuped/evicted` 两个属性；我们只有一个 `pageId` ⇒ **只能表达 L1 在/不在，无法表达"在 L2"**。

### 4.2 我们的"第二本账"是另一张表，不在树节点上

`src/models/qwen3_5.cpp`：`Qwen35LinearPrefixSnapshots()`（`:4883` / `:8179` 两处定义，配 `Qwen35LinearPrefixSnapshotsMutex()` `:4877` / `:8173`）。
**⇒ 线性注意力状态快照表与页池 trie 是两个独立容器、各自淘汰，没有一条记录同时挂两者。**

### 4.3 为什么"主机内存里没有 KV"——代码级原因

`src/models/qwen3_5.cpp:4948` `Qwen35LayerIsLinearAttention(const Qwen3_5Model *model, int layer)`；记录侧 `:10538` `if (!Qwen35LayerIsLinearAttention(this, i)) {`（即**非**线性层直接跳过，不拷）。`TryRecordPagedPrefixCacheExtra` 由此只拷线性层状态，**KV 字节一个都不进主机内存**。

### 4.4 补 L2 的"单点入口"（骨架，未实现、未批准）

`src/utils/disk_prefix_cache.cpp:3701` `bool ObjectBytes(const std::string &hash, std::string &out, std::string &error)` —— `grep -n 'ObjectBytes(' src/utils/disk_prefix_cache.cpp` 得 12 处调用者。**口径精确化（避免夸大）**：`ObjectBytes` 是 v4 **所有对象**（清单/state/manifest/KV 块）从盘上取字节的**唯一入口**；KV 块字节被 `Load()` 放进 `state->v4Objects`（`:1469` `std::map<std::string,std::string> v4Objects;`，`:1880` 赋值），命中路径的 `ReadMany` 从**内存**里取（`:1910-1912` `state->v4Objects.find(block.objectHash)`）。⇒ 它是"**盘→内存**"的单点，不是命中路径上"内存→用"的单点。**若要做 L2，最自然的挂点是在它前面加一层按对象 hash 键控的字节预算 LRU（缓存的是"已经从盘上读出来的字节"）。**
**已有的胚胎（如实说明，不是"从零"）**：`src/utils/disk_prefix_cache.cpp:2464` `constexpr size_t kV4RecordCacheSlots = 16;`（`V4RecordCacheEntry entries[kV4RecordCacheSlots]` `:2474`）—— **已经是主机内存里的原始记录字节缓存**，但它是"按记录的单槽读缓存"、**不是 KV 层**、**不带层标记**、容量 ≈120 MiB。

---

## 5. 差距表（我方 ⇒ 业界做法）

| 差距 | 业界的成熟做法（一手证据） | 我方现状（一手证据） |
|---|---|---|
| L2 主机内存 KV 副本 | `ComponentData.host_value`（`components/base.py:52`）；`backuped` 属性（`unified_tree_core.py:162-164`） | **不存在**；主机只存线性状态快照（`qwen3_5.cpp:10538` 跳过非线性的 KV） |
| 一本账 + 层标记 | 一个 `UnifiedTreeNode`、一份 `ComponentData` 同时挂 `value`/`host_value`（`unified_tree_core.py:111-124`） | `CacheTrieNode` 只有 `pageId`（`fastllm.h:704-711`）+ 独立快照表 ⇒ 两本账、零层标记 |
| 层选择的淘汰 | `EvictLayer{DEVICE, HOST, ALL}`（`components/base.py:58-63`） | 各自淘汰，无统一层选择 |
| 匹配返回分层长度 | `MatchResult.device_indices` + `host_hit_length`（`base_prefix_cache.py:256-281`） | 靠 `QueryPagedPrefixCacheExtra` 夹取合成 |
| L3 元数据 | **实时问后端**、不入账（`hicache_design.mdx:71`；`hicache_storage.py:329-340`） | 已做（`MatchPrefixes` 一条 SQL）——**这一条我们与业界一致** |
| L3 预取门槛 | 默认 256 token（`hicache_design.mdx:96`；`cache_controller.py:297`） | 未做 |
| 恢复与计算重叠 | `Compute-Transfer Overlap`：装 layer N+1 与算 layer N 并发（`hicache_design.mdx:153`） | 未做（＝路 A / B2 / P7） |

---

## 6. 未取得 / 不确定项（禁止用"应该/大概"补齐）

1. §2 vLLM、§3 LMCache/KVBM **尚未核对完成**，本文件暂不结论。
2. SGLang 本地 checkout（`f03a1837`）与「handoff 里引用的那份 HiCache 文档」是同一仓库，但**文档描述的 `HiRadixTree` 类名在当前源码中不存在**（`grep -rln 'HiRadixTree' python/sglang/srt/` = 0 命中），当前实现叫 `UnifiedRadixCache` / `UnifiedTreeCore`。**⇒ "文档与实现存在重命名漂移"，我按源码为准**；两版之间是否有语义变化，**未核对**。
3. 未核对 SGLang 的 L2 淘汰/写回**在 TP 多 rank 下的一致性细节**（文档只说 `all_reduce(op=min)`）。
