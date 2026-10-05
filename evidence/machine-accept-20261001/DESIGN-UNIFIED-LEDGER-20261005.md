# 设计文档：一本账 ＋ 三层数据（分级方案）

- **日期**：2026-10-05
- **状态**：**仅设计，未实现、未批准**。所有代码落点为只读核对所得，行号会漂移，动手前必须 `grep -n` 重新定位。
- **作者口径**：本文件区分「**已验证事实**（有 file:line 或实测）」与「**推断**」；推断一律显式标注。
- **用户要求**：先用**小白能懂的话**说明（见 §1），再给可评审的工程细节（§2 起）。
- **配套证据**：同目录 `INDUSTRY-ACCOUNTING-20261005.md`（业界四家一手核对）。

---

# §1 大白话版（不要求懂代码）

## 1.1 现在的状况，用图书馆打比方

我们这套缓存现在像**三个各自记账的仓库**：

1. **一号仓库（显卡显存）**：有一张卡片，写着"第几号架子"。
2. **二号仓库（电脑内存）**：**没有货**。我们内存里只放了一种"笔记本"（模型里那 48 层的线性状态），**不放真正的货**。
3. **三号仓库（SSD 硬盘）**：货是真的有，但我们**不为它记账**，每次要用就跑过去问一句"这个在不在"（这一条我们已经做对了）。

**问题**：一号仓库的卡片上，**只写"在不在自己这儿"，没写"二号仓库有没有备份"**；而二号仓库的笔记本，**根本没有登记进那张卡片**。所以两张卡片各自为政、各自扔东西，谁也不知道对方有什么。

## 1.2 业界在做什么（一句话）

**把"货在哪一层"这件事，写在同一张卡片上**——这卡片就是"一本账"。
顺带说明：**不是所有大厂都这么干**。我核对了四家一手源码：

| 家 | 卡片的形态 | 算不算"一本账" |
|---|---|---|
| **SGLang** | 一张卡片上同时写"在显存"和"在内存"两个字段 | ✅ **是** |
| **vLLM** | 显存一张卡片、内存一张卡片、硬盘一张卡片，用的时候挨个问 | ❌ 不是（它自己的代码注释里写着"以后应该合并成一遍扫描"） |
| **LMCache** | 每个后端各有一本小账；只有多进程模式下有一本"总目录" | ⚠️ 部分 |
| **NVIDIA KVBM** | 一个共享的"钥匙串" **＋** 每层各自权威的库存 + 每层的在场计数 | ⚠️ **半本账**（比 vLLM 近，比 SGLang 远） |

## 1.3 我们能不能做到？能，而且比想象的近

**关键发现**：二号仓库要放的那种"笔记本"（线性状态），**我们其实已经在内存里有了**，只是**没往卡片上登记**。

所以第一步不是搬货，而是**把已有的东西登记到同一张卡片上**——就像把二号仓库的库存录进一张总表。
**这一步不动任何数据、不改任何计算，理论上不会改变任何运行结果**，所以风险极低，而且能用"秒级、不占显卡"的测试（T0）验证。

## 1.4 但要先讲清楚一件让你失望的事

**把账做统一，GPU 的 3.94 秒空转不会变少一分钟都不会。**
因为那 3.94 秒是"显卡在等人把数据搬过来，自己没活干"。**账本记得再整齐，也还是要等数据。**
**真正能减少那 3.94 秒的，只有把"搬数据"和"算数据"重叠起来**（这是业界 SGLang 明确写了的做法，也是我之前说的"路 A"）。

所以：
- **对标准（一本账）** → 买的是"和业界一样"，你的报账是 **X=Y（3.94 → 3.94 秒）**。
- **消空转** → 只有路 A 能做到，报账才是 **X < 3.94 秒**。

---

# §2 目标与非目标

## §2.1 目标（分级，可独立停）

| 级 | 名称 | 一句话 | 数据是否已存在 |
|---|---|---|---|
| **①** | 一本账（语义层） | 让 trie 节点能表达"这段前缀在 L2 也有一份" | ✅ 已存在（线性快照） |
| **②** | 线性 L2 生效 | 命中判定真正去读 L2，而不只是夹取合成 | ✅ 已存在 |
| **③** | 全 KV 进 L2 | 让主机内存里也有**真 KV** 副本（对标 SGLang 的 `host_value`） | ❌ 需新增拷贝 |
| **④** | 恢复与计算重叠 | 把数据搬运藏到计算背后（＝路 A / B2 / P7） | — |

## §2.2 非目标（本轮明确不做）

- 不改 `DiskPrefixV4Store` 的**落盘格式**（v4 格式不变；`FORMAT` 文件不动）。
- 不改模型权重、不动 `/mnt/nvme/Qwen/`、不动项目外真 store。
- 不做 vLLM 式的"每个 medium 一个 manager"重构（那是另一种形态，不是我们的对标对象）。
- 不改 `--kv_cache_limit` 相关的页池计算（已知它对页池无效，成因未定位，单独立项）。

---

# §3 现状（只读核对，file:line）

## §3.1 三本数据结构

| 层 | 载体 | 落点 |
|---|---|---|
| L1（显存） | `CacheTrieNode.pageId` + `pageTimestamp[pageId]` 代际校验 | `include/fastllm.h:704-711`；校验点 `src/fastllm.cpp:6193`、`:6199` |
| L2（主机内存） | `Qwen35LinearPrefixSnapshots()`（线性状态快照表） | `src/models/qwen3_5.cpp:4883`、`:8179`（定义）；锁 `:4877`、`:8173` |
| L3（SSD） | `DiskPrefixV4Store`（`ObjectBytes` 是盘→内存唯一入口） | `src/utils/disk_prefix_cache.cpp:3701` |
| **缺** | **trie 节点 ↔ L2 快照表 之间的任何引用** | — |

## §3.2 为什么主机内存现在"不算 L2"

- 记录侧只拷线性层：`src/models/qwen3_5.cpp:10538` `if (!Qwen35LayerIsLinearAttention(this, i)) {`（**非**线性层直接跳过）。
- 全注意力层的 KV **不进主机内存**。
- 读路径上的 `state->v4Objects`（`disk_prefix_cache.cpp:1469`/`:1880`/`:1910`）与 16 槽记录缓存（`:2464 kV4RecordCacheSlots = 16`）确实是主机内存里的 KV 字节，但它们是**按对象、随时可丢的读缓冲**，**不是**按预算持久的 L2 层。

## §3.3 淘汰现状

两本账**各自淘汰、互不知情**，由 `QueryPagedPrefixCacheExtra` 事后夹取合成（见 `AGENTS.md` 末节 §5 的对照表）。

## §3.4 实测口径（本轮新增，必须随数字引用）

- L2 预算的**唯一可用口径**：最后一个检查点（`length=16000`）新增 12 个对象 / 33,846,576 B = **32.28 MiB** ⇒ **2115.4 B/token**。
- 外推：27 GiB 主机预算 ≈ **13.7 M token** 的 L2 KV；2 GiB ≈ **1.0 M token**。
- **禁用**推算式 `head_dim × num_kv_heads × full 层数 × 2`（已被实测推翻 183×；`kObjectBlock` 只是指向载荷的 JSON 清单，真载荷在 `kObjectData`）。
- 来源与完整推导：`INDUSTRY-ACCOUNTING-20261005.md` §2b。

---

# §4 分级设计

## §4.1 级①：一本账（语义层）

### 设计

**核心：给 trie 节点加一个"L2 引用"字段，并让快照登记点同时写它。**

```cpp
// include/fastllm.h:704 CacheTrieNode（示意，未实现）
struct CacheTrieNode {
    int pageId = -1;              // 既有：L1（-1 = 不在显存）
    long long timestamp = 0;      // 既有：L1 代际
    std::string extraKey;         // 既有
    std::unordered_map<uint64_t, CacheTrieNode*> children;  // 既有
    CacheTrieNode *parent = nullptr;                        // 既有
    uint64_t edgeHash = 0;        // 既有

    // ★ 新增：L2 引用 + 代际
    //   二者必须一起用：快照被淘汰时 hostEpoch 自增 ⇒ 旧引用立即失效（与 pageTimestamp 同套路）
    uint64_t hostSnapshotId = 0;  // 0 = L2 没有
    uint64_t hostEpoch = 0;
};
```

**四个必须同时处理的点（缺一不可）：**

1. **登记**：在写快照的那几处（`src/models/qwen3_5.cpp:10402`/`:10481`/`:10538` 一带）同时把 `hostSnapshotId`/`hostEpoch` 写到**对应前缀的 trie 节点**上。
2. **失效**：快照被淘汰时 `hostEpoch` 自增（或把 `hostSnapshotId` 置 0），防止悬空引用。
3. **查询**：`QueryPagedPrefixCacheExtra` 增加"L2 命中长度"，与既有 `memoryLength`（L1）一起返回分层长度（对标 SGLang `MatchResult.device_indices` + `host_hit_length`，`base_prefix_cache.py:256-281`）。
4. **淘汰按层**：引入层选择（对标 SGLang `EvictLayer{DEVICE,HOST,ALL}`，`components/base.py:58-63`）。

### 为什么这一步"零行为变更"

- 只**多写一个字段**，不改任何判定分支的返回值；
- L2 命中**尚不参与**决策（级②才接）；
- 因此 `memory_tokens`、命中长度、输出字节都**不应变化**。

### 工作量

| 项 | 估计 |
|---|---|
| 文件 | 3 个（`include/fastllm.h`、`src/fastllm.cpp` 的 PagedCacheManager、`src/models/qwen3_5.cpp`） |
| 行数 | **约 150–250 行**（含注释与自检） |
| 新参数 | 建议加一个默认**关**的开关（如 `FASTLLM_PREFIX_CACHE_UNIFIED_LEDGER=1`），便于 A/B |

### 风险

| 风险 | 严重度 | 缓解 |
|---|---|---|
| **悬空引用**（快照淘汰后 trie 还指过去） | **高** | 必须 `hostSnapshotId` + `hostEpoch` 双字段，查询前校验 epoch；与 `pageTimestamp` 同一套路（`fastllm.cpp:6199`） |
| 命中长度**意外变化** | 中 | T0 对拍 132/132 必须仍 PASS；`memory_tokens` 必须逐字符不变 |
| 编辑事故（删掉下一函数头） | 中 | 每次编辑后 `grep -n` 回读目标符号（EXP:537 的教训） |

## §4.2 级②：线性 L2 生效

### 设计

命中判定时**先查 L2**（读 `hostSnapshotId`），L2 命中长度与 L1 命中长度**拼接成连续前缀**（L1 在前、L2 在后，与 SGLang `MatchResult` 语义一致），再决定是否去问 L3。

### 关键未知（必须在级②开工前实测）

**L2 命中到底省不省时间？** 现在线性快照的读取路径是否已经在请求路径上、读一次要多久——**未测**。若它本来就很快，级②收益可能接近 0。
⇒ **级②的第一件事是测量，而不是写代码。**

### 工作量

约 **120–200 行**，2–3 文件。

### 风险

- 拼接语义写错 ⇒ 命中长度与输出变化（T0 可挡）。
- L2 命中与 L1 命中的**边界对齐**（页对齐）必须与既有 `floor(prompt/128)*128` 规律一致。

## §4.3 级③：全 KV 进 L2

### 设计

- **读侧**：在 `src/utils/disk_prefix_cache.cpp:3701 ObjectBytes` 前加一层**按对象 hash 键控、带字节预算的 LRU**（这就是"主机 KV 池"）。
- **写侧**：记录检查点时，把 KV 也写一份进 L2（参考 SGLang `write_through` / `write_through_selective` / `write_back` 三档，`hicache_design.mdx:124-128`）。
- **预算**：接到既有 host 预算口径（`FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB` 一族，`src/models/qwen3_5_persistent.inc:39-91`；自动模式实测 watermark ≈ 26,998,734,848 B）。

### 必须如实说明的代价

- **写放大**：vLLM 的做法是"**Always offload to all tiers**"（`tiering/manager.py:9-13`）——存一次盘也要进一层内存。我们若照做，每次检查点会多一次内存拷贝（实测 **2115.4 B/token**）。
- **内存被挤**：L2 预算与线性快照、写队列**同池竞争**。
- **GPU 空转不变**：级③省的是 SSD 读盘时间，**不省 GPU 空转**。

### 工作量

约 **300–500 行**，3–5 文件；**风险最高**（拷贝带宽、预算、并发）。

### 风险

| 风险 | 缓解 |
|---|---|
| 预算被打穿 / OOM | 显式预算 + 硬上限 + 水位日志（既有 `ssd-watermark` 一类） |
| 拷贝成为新瓶颈 | 先只对"热"记录放 L2（`write_through_selective`），并测拷贝耗时 |
| 与 v4 去重/校验语义冲突 | L2 只缓存**已通过校验的字节**（可复用 16 槽缓存的结论位） |

## §4.4 级④：恢复与计算重叠（＝路 A，唯一能消空转）

### 设计

把恢复动作搬出请求路径：`src/models/basellm.cpp` 的 `tryRestorePrefixCache`（`grep -n "tryRestorePrefixCache" src/models/basellm.cpp`）与 `src/models/qwen3_5_persistent.inc` 侧的接管点。
**已知陷阱**：`releaseAndReinitRequest` 会 `intParams.clear()` ⇒ "在途"标志必须放在**不被它清掉**的地方（`ctx` 成员或独立 map）。

### 业界依据（一手）

SGLang `hicache_design.mdx:152-153` 原文：
> *"**Compute-Transfer Overlap**: During the prefill phase, when transferring data from CPU to GPU, HiCache overlaps layers by concurrently loading the KV cache of layer N+1 while computing layer N. This effectively hides data transfer latency."*

### 工作量

约 **150–400 行**，3–4 文件。**这是唯一能把 3.940 s 压出数的一级。**

---

# §5 回退路径（每一级都必须能单独回退）

| 级 | 回退动作 | 验证 |
|---|---|---|
| ① | `git restore -- include/fastllm.h src/fastllm.cpp src/models/qwen3_5.cpp`（回退到动手前的 commit） | `git status` 干净、`grep -n "hostSnapshotId" src/` = 0 命中、重编后 T0 仍 PASS |
| ② | 同上 + 关掉开关（默认关） | T0 132/132、`memory_tokens` 不变 |
| ③ | 关掉开关（L2 关闭 ⇒ 行为回到只有 v4Objects 读缓冲） | T0 + T1 数字回到基线噪声带 |
| ④ | 关掉开关（恢复回到请求路径） | T1 的 GPU 窗口回到 **3.940 s** |

**通用前置**（【回退前置三问】）：
1. **能不能回退？** 能——每级都在**新开关默认关**的前提下落地，回退 = 关开关或 `git restore` 到确切 commit。
2. **是否破坏性？** ①②④ 不是（纯新增字段/路径）；③会新增主机拷贝与预算占用，属**有代价但非破坏性**。
3. **动手前状态记录了吗？** 必须记录：`git rev-parse HEAD`、产品库 sha256、`git status --porcelain` 三条。

**禁止项**：不 `git reset --hard`、不 `push`、不合并 master、不删除证据目录、不写项目目录外。

---

# §6 验收判据（每级的"过"是什么）

## §6.1 通用硬判据

| # | 判据 | 工具 |
|---|---|---|
| G1 | 输出**逐字节一致** | `evidence/tools/ssd_output_ab.py`（H=命中 / M=不命中） |
| G2 | T0 对拍 **PASS 132/132** | `evidence/tools/ssd_match_prefixes_probe.build.sh` |
| G3 | `memory_tokens` 与命中长度**不回退**（级①②必须逐字符不变；级③允许变长但要单独说明） | T1 日志 `[Prefix SSD] lookup:` 行 |
| G4 | 返回元数据指纹**逐字符不变** | 与 B1 同一口径 |
| G5 | 跑完自清理：8080 空 / 无 python3 / GPU5–9 全 0 | R10 |

## §6.2 分级判据

| 级 | 专属判据 |
|---|---|
| ① | **零行为变更**：G1+G2+G3 全过；新增 `hostSnapshotId`/`hostEpoch` 在日志里可观测（打印一条 `[PrefixCache] ledger: l1=%llu l2=%llu l3=ask`） |
| ② | L2 命中长度出现且**非零**；命中长度 = L1 + L2 连续前缀（页对齐）；L2 命中**耗时收益**有实测数（毫秒级） |
| ③ | L2 命中在真实请求上发生（`grep` 出 `l2_hit` 状态量）；SSD 读字节下降（对标 A1 的 `rchar 3351 → 615 MiB` 口径）；**写放大有实测** |
| ④ | **「GPU 空闲窗口 X 秒 → Y 秒」**：X=3.940 s（基线实测），Y 由 T1 的"窗口内 0% 空闲样本数"测出 |

## §6.3 报账规矩（用户立规）

每级做完必须回答：**「它把 GPU 空闲窗口从 X 秒压到 Y 秒？」**
- ①②③ 的诚实答案预计是 **X=Y（3.940 → 3.940 s）**（**级②③ 若在 T1 上测出空转变化，以实测为准，不许照抄这句**）。
- ④ 才应该出现 **Y < 3.940 s**。

---

# §7 测试纪律（用户指定，违反＝返工）

- 跑前先判定「本次要验证的东西**能否提前复现**」；能复现的**必须**用 T0（秒级、无 GPU）。
- **定位/回归禁止长跑**；长跑（147456 / 256000 token）**只允许最终验收一次**。
- 同一个 run 目录**不跑第二次**（会覆盖日志）；跑前先归档。
- **T0 只覆盖一个检查点长度（14336）** ⇒ 级③的预算与写放大**不能只靠 T0**，必须设计新的 T0 用例或上 T1。

---

# §8 工作量与顺序建议（我的推荐，不是已批准方案）

```
① 一本账（150–250 行，风险低，T0 可验）
      ↓ 必须过了 ① 的零行为变更验证
② 线性 L2 生效（先测耗时，再写码；120–200 行）
      ↓
④ 恢复与计算重叠（150–400 行）★ 唯一能改 X→Y 的一级
      ↓
③ 全 KV 进 L2（300–500 行，风险最高）
```

**理由**：①是②③的账本地基；②是"用已有的东西验证账本可用"；**④排在前面的唯一理由是你的当前目标**——它是唯一能把 3.94 s 压下去的一步；③最重、风险最高、且对目标零收益，放最后。

---

# §9 未验证项 / 必须在动手前补的测量（禁止用"应该/大概"补齐）

1. **L2 命中能省多少时间**——未测。级②必须先测。
2. **线性快照表的淘汰节奏**：多久淘汰一次、淘汰时与 trie 的同步代价——未测。
3. **级③的写放大实测值**——未测（只有预算外推 2115.4 B/token）。
4. **LMCache / KVBM 的账本细节**：子代理已给出一手结论（见下 §10），但**其 §F 不确定项**（obj/p2p/kvcr tier 的淘汰、KVBM 部分 manager）未闭合。
5. **④ 的时间预算分解**：3.940 s 里"读盘 / 拷贝 / 同步"各占多少——**未测**，这是④能否达标的前提。

---

# §10 业界四家结论（摘要；全文见 `INDUSTRY-ACCOUNTING-20261005.md`）

| 家 | 分层 | 账本 | 是不是"一本账" |
|---|---|---|---|
| **SGLang**（`f03a1837`，本地） | L1 GPU / L2 主机 / L3 存储 | **一个 `UnifiedTreeNode`，同一记录挂 `value`(L1) + `host_value`(L2)**；L3 实时问、不入账 | ✅ **是** |
| **vLLM**（`08e03df9`，本地） | GPU / CPU primary / secondary(STORAGE) | **4 类互不相同的结构**：GPU `BlockHashToBlockMap`、CPU `CachePolicy.chunks`、fs tier "文件名即索引"、各 tier manager 内部状态；**per-block 条目无层字段** | ❌ 不是（其自身 TODO `simple_kv_offload/manager.py:392-393` 承认应"单遍扫描 GPU+CPU 两个池"） |
| **LMCache**（`dev` @ `3efdd261`） | **官方就是两层**：L1 fast（默认 CPU 内存，设 `--gds-l1-path` 时可换成 NVMe）＋ L2 persistent；**不记 GPU** | 进程内模式无全局索引（tier 身份=后端名）；**多进程模式有 fleet-wide `KeyDirectory`**：`ObjectKey → _KeyRecord{placements: [Placement{instance_id, incarnation, tier, backend, size_bytes, shared}]}` | ⚠️ **部分**（MP 模式的总目录最接近） |
| **KVBM**（`main` @ `d39d11af`） | **G1 GPU / G2 Pinned DRAM / G3 NVMe / G4 外部服务**（官方架构文档原文） | 一个共享 `BlockRegistry`（`PositionalRadixTree`）＋ **每个句柄上按层计数的在场标记** `presence_markers: HashMap<TypeId,u32>`；权威库存仍是每层各一个 `BlockStore` | ⚠️ **半本账**（比 vLLM 近，比 SGLang 远） |

**四家的共同点（可以放心照抄的）**：
1. **L3/持久层的元数据不集中持久化，靠实时查询**（SGLang 原文；vLLM 逐层 `lookup()`；LMCache 无全局索引；KVBM 的 G3/G4 亦如此）。
2. **查询顺序 = 本层优先、逐层下探、首个命中即止**（vLLM `tiering/manager.py:383-410` Algorithm 原文；LMCache 按后端列表顺序 splice；KVBM 先并集再按原始序列"首个空洞"截断）。
3. **淘汰要能按层选择**（SGLang `EvictLayer`；KVBM `LruBackend`/`MultiLruBackend`/`LineageBackend`）。

**四家的分歧（不能照抄的）**：层标签的词汇（L1/L2/L3 vs medium×locality vs G1–G4）、账本粒度（一条记录多字段 vs 每层一本 vs 共享注册表＋在场计数）。

**⇒ 结论**：`一本账 ＋ 三层数据` **是 SGLang 的口径**，不是"业界统一标准"；但"**一本账**"这个方向，**KVBM 已经用另一种做法（共享注册表 + 按层在场计数）走到了半路**，说明它不是学术偏好而是工程共识方向。
