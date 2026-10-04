# 长上下文 SSD 前缀缓存：调研结果与修复方案（2026-10-02）

冻结候选：`65d7791da88fd83e0829eaede55a537cd57c5bbd70410b3d232d84223e0829ee`（本次全程未改动产品代码）
证据：`evidence/machine-accept-20261001/RANDOMSEG-R4-RESULT.md`、`RANDOMSEG-RUN{1,2,3}-VOID.md`、`FINDING-v4-payload-bounds.md`、`build-rewrite/ssd-throughput-v4/random-seg-2026100{1b,1c,1d}/`

## 0. 结论速览
1. **能修，且不需要重构写核心**。格式/原子性/恢复语义已被独立审计（`missing_refs=0 / orphan_leaked=0 / catalog_journal_consistent`）与破坏性测试（B7 目录损坏自愈、强杀重启、真两进程争用、撕裂/短写 96/96）证明正确。
2. 长上下文失败的**四个真因全部在写侧**，均已定位到 `文件:行`；**读侧无缺陷**（候选枚举无长度上限、无数量上限、`identity` 全同是设计如此）。
3. 分两阶段修：**阶段 1（≈40 行，不改 v4 记录布局、不作废既有缓存）即可让长前缀落盘并命中**；阶段 2 是把落盘粒度对齐业界（页/块级），属长期优化。

## 1. 关键实测（本轮 r1–r4）
| 项 | 实测 |
|---|---|
| 随机分段累积到 256K | 13 段，末轮 `prompt_tokens=256026` ≤ 262144−256 ✅ |
| 会话内命中 | 末段 253952/256026 = 99.2%，但 `restored source=memory` 12 次、`source=ssd` **0** 次 |
| 重启后重放 256K | `cached_tokens=0`，`CACHE-MISS reason=prefix_mismatch candidates=0`，冷跑 337.4s ❌ |
| 重启后重放 9K | `cached_tokens=8192` ✅ |
| 磁盘最深可用检查点 | `length=47104`（`catalog.sqlite3`），其后整轮 `live_checkpoints` 恒 77、`journal calls=0` |
| 跳过分类 | `host_budget_no_victim` 90、`gpu_pin_budget` 4、`v4_record_payload_bounds` 4、`ssd_d2_submit` 3、`dedup_joined` 1 |
| 独立审计 | `returncode=0`、`live_roots=77`、`missing_refs=0` |
| 落盘节拍 | μ 中位 833.5 ms ≤ λ/1.2 = 7651 ms ✅ |

## 2. 四个真因（文件:行，全部写侧）
| # | 真因 | 位置 | 后果 |
|---|---|---|---|
| **R1** | `FlushObjects` 失败只 `--sequence; return false`，**不清 `pendingObjects/pendingBytes`**（清空仅在成功分支） | `src/utils/disk_prefix_cache.cpp:2904-2908` / `:2926-2927` | **一次超限后脏批次反复带上、越滚越大 ⇒ 整个 store 永久停止写入**（r4 第 77 笔之后 `journal calls=0`）。这是"长前缀零命中"的直接主因 |
| **R2** | `pendingBytes>=8MiB` 才 flush，而单对象最大 `ChunkBytes=8MiB` ⇒ OBJECT_BATCH 载荷（表+region）可 > 16 MiB 上限 | `disk_prefix_cache.cpp:2943-2946`、`include/utils/disk_prefix_cache.h:28`、`include/utils/disk_prefix_format_v4.h:30` | 触发 R1；换算：16 MiB ÷ 3.3 KB/token ≈ **仅 5080 token/条**即触顶 |
| **R3** | `TryAdmit` 已发票（扣额度、占 slot）后，`gpu_pin_budget` 不足直接 `return`，**未归还票**；`kPinnedSlots=4` | `src/models/qwen3_5_persistent.inc:1153` → `:1243-1248`（释放点 `:1201-1206`）、`include/utils/disk_prefix_write_coordinator.h:118` | 4 次拒绝即泄漏 4 张票 ⇒ 之后 `TryAdmit` 恒 `CapacityUnavailable` ⇒ 全部检查点**永久**被拒，**只能重启**。铁证：关闭时 `host_credits=485408768` **= 4 × 121352192** |
| **R4** | 复用的 `ResponseContext` 带着上一条请求的 `ExportState`（`issued=8192`），`exports` 只在 `Removed(ctx)` 清 | `.inc:1128-1131` / `:946-952` | lane B 开头 2048/4096/6144 三笔**根本没入队**（`capture skip: issued=8192`） |
| R5 | `gpu_pin` 单设备上限**硬编码** `min(256MiB, 池/10)`，无 env 可调 | `.inc:532-541`（判定 `:1243-1248`） | 状态 ~3.3–3.6 KB/token ⇒ 最大可写 **≈73728 token**（与 77824/79872/81920/83968 四点超限吻合） |
| R6 | `InFlightBytes()` 刻意不做读侧收尾；`pipelineHeldBytes` 仅由 Reap/取消/背压释放 | `disk_prefix_cache.cpp:2423-2426`、`:3836-3841` | 长期挂账；**"190/383 MB 的确切来源无法确定**（静态读不出，需插桩） |

## 3. 修复方案
### 阶段 1（必修，≈40 行；**不改 v4 记录布局、既有缓存不失效**）
| # | 改动 | 位置 | 规模 |
|---|---|---|---|
| 1（R1） | flush 失败**回滚/清空**脏批次（或改为"只丢该批、保留后续可写"） | `disk_prefix_cache.cpp:2865-2929` | 几行 |
| 2（R2） | 入队前预判 `pendingBytes+bytes+表开销 > 上限` 就先 flush；或 `ChunkBytes` 8 MiB→≤4 MiB | `:2943-2946` / `disk_prefix_cache.h:28` | 几行 |
| 3（R3） | 加 RAII 守卫：`admitted && !enqueued` 离开作用域即 `Complete(Cancelled)` | `.inc:1151-1217` | ~10 行 |
| 4（R5） | `gpu_pin` 上限改 env 可配（默认建议 ≥1 GiB 或池/4） | `.inc:540` | ~7 行 |
| 5（R6） | 拆分 reason（`admission_slot_exhausted` vs `host_budget_no_victim`）+ 准入路径有界非阻塞 Reap | `.inc:1195-1200`、`disk_prefix_cache.cpp` Reap 路径 | ~5 + 20–30 行 |
| 6（R4） | 修跨请求脏 `ExportState` | `.inc:1089` / `:946-952` | 几行 |

### 阶段 2（对齐业界，长期；会触及落盘组织，须先设计与格式兼容）
7. **落盘单元改为 256–512 token 子块 + 父哈希链**（一条大记录 → 多条小块；单对象自然降到 ~1 MB 级）。
8. **恢复语义**：连续前缀 + **允许部分命中** + **多 pool 连续前缀交集裁剪** + **内容校验**（防 LMCache issue #2206 那类"部分块重叠导致输出错误"）。
9. **淘汰**：预算满时**先按 LRU 找未被 pin/lease 引用的最旧受害者淘汰，再考虑丢新块**（不再"无受害者丢最新"）。
10. **I/O 形态**：大文件+偏移 或 bucket 聚合（避免"一对象一文件"的元数据风暴）。

## 4. 业界对照（均附链接，详见子代理调研原文）
| 维度 | vLLM | LMCache | SGLang HiCache | Mooncake | TRT-LLM | KVBM | llama.cpp | 我们（现状） |
|---|---|---|---|---|---|---|---|---|
| 粒度 | 16 token/块 | **256 token/chunk** | page（默认 1，建议 64） | 512 token 块 | 32 token/块 | `[layers][page]` | 不分块（整上下文一文件） | **2048 token/条** |
| 单对象上限 | 无（对象小） | 无（总量预算） | 128 页/批、超限拆批 | 调用方给 slice | 无（总预算） | 无（GB/块数） | 无 | **16 MiB（整笔拒写）** |
| 预算 | GPU 0.92 + `kv_offloading_size` | CPU 5 GB / 磁盘默认关 | ratio 2.0 或 GB | 水位 90%/淘汰 5% | `host_cache_size`/`disk_cache_size` | CPU ≥100 GB、disk ≥ CPU | `n_ctx_checkpoints` | **8 GiB + 每设备 256 MiB 硬编码** |
| 淘汰 | 池内 LRU | LRU/ARC + 水位 | LRU + lock_ref 保护 | 近似 LRU + lease/pin | 优先级 LRU + 叶子块 | presence_lfu | **淘汰最旧**检查点 | **无受害者丢最新** |
| 恢复 | 最长连续前缀，余量重算 | 遇第一个缺 chunk 即断 | 连续页前缀 | 前缀哈希链 | radix + 部分块复用 | `prefix_hash` 分组 | 检查点+最长公共前缀 | 扁平 SHA256 精确等长匹配（无上限） |
| 写入时机 | 满块即缓存 | prefill 中分批 store | 边推理边写、backup 线程 | 逐层 RDMA 重叠 | — | 事件驱动 | 流式写文件 | 边推理边写（流水线） |

## 5. 验收方案（修完必跑）
1. `random-seg` 同一场景复跑（16 随机流量 + 3 并发 + 13 段累积到 256K）；
2. 停服 → `测试/ssd_audit_cache_v4.py` 独立审计（要求 `returncode=0 / missing_refs=0`）；
3. **重启命中必须从 0 变为 >0**（B-final），且 `restored source=ssd` 出现；
4. 判据②零跳过需重新评估（阶段 1 修掉 R1/R3 后应显著下降，但 R5 的 73728 token 上限仍在，除非同时改 env 值）；
5. **P5 门限重跑**（阶段 1 的"提前 flush"会增加记录条数与 IO 次数，吞吐/延迟 μ≤λ/1.2 需重算）。

## 6. 未查证 / 不确定（不得当结论）
- `store_inflight` 长期 190675358/383452220 的确切产生点（静态读不出，需插桩或内存复现）。
- 49152/51200 首次触发 `v4_record_payload_bounds` 的确切对象大小组合（日志无逐对象明细）。
- lane B 24576…75776 那批长度的确切归宿（无对应 `write_skipped` 行）。
- 阶段 2 的元数据/文件数开销未评估（LMCache FilePerKey 自述"不 scale 到百万对象"，Mooncake 用 256 MB/500 key 聚合）。
- "修完是否真能落盘并命中"**未实测**（只读调研，未编译未跑 GPU）。

## 7. 代价与风险（如实）
- **只要动产品代码，冻结候选即作废**（库哈希变），P5 必须重跑 —— "定向改造"与"重构"在这一点上相同；差别是阶段 1 约 40 行、风险低，重构则是全量重验。
- 阶段 2 触及落盘组织，**可能改变 v4 记录/索引布局**（需版本兼容设计，否则既有缓存不可读）。
- 阶段 1 的语义变化："提前 flush"增加记录条数与 IO 次数；"pipeline 满先淘汰旧"改变过载时保留谁。
