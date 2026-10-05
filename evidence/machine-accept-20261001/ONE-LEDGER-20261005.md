# 「一本账」两半落地验收报告（2026-10-05，用户批准）

> **一句话**：对标 SGLang HiCache 官方设计，把"**本地账记全**"与"**L3 实时问一次**"两半都做了。
> 实测：命中长度从"≤prompt 的最大 2048 整数倍"回到**真正的页对齐前缀**（60K 档 **49152 → 60544，+11392 token**），
> 且 **H/M 输出逐字节一致 4/4**、快照拷贝 **127 → 8 次**、T1 两轮 **19.773/14.572 s → 10.453/3.267 s**。

- 库 sha256（本版）：`a1dd415201287afeaf3d6a1c1cc3c33f4ed46640fba57aa6bfdbb555d31a0255`
- 对照库 sha256（B1 时）：`ae831140cd88f3dbc6f02d7351200a51ba96be07a05f64fe3bc9239ceae9a004`
- 改动前 git head：`9caa3667`
- T0 对拍探针 sha256：`1f740f81385734cb55e4f73565e71389ffb42655d141b49bafcd0275d26a1b01`

---

## 1. 对标的业界原文（本轮父会话亲自抓，HTTP 200）

来源：SGLang 官方 `docs/docs/advanced_features/hicache_design.mdx`
（经 gitee 镜像取得：`https://raw.giteeusercontent.com/mirrors/sglang/raw/main/docs/docs/advanced_features/hicache_design.mdx`）

> In RadixAttention, **each node of the RadixTree corresponds to the KV cache of a consecutive span of tokens in GPU memory.**
>
> HiRadixTree … each node … **records where that KV cache is stored**—whether in local GPU memory, CPU memory, L3 storage, or multiple of these tiers. …
> However, to reduce overhead, **HiRadixTree does not store or continuously synchronize metadata for L3 KV cache. Instead, when accessing L3 data, it queries the backend in real time** to retrieve the necessary metadata.
>
> When the system receives a new request, it **first searches the local L1 and L2 caches** for matching KV caches. **For parts not found locally**, it attempts to prefetch from L3. … If the length of hit cache in L3 exceeds a threshold (**default: 256 tokens**), a prefetch operation is triggered.

**⇒ "一本账"= 两半**：**本地账记全**（账随数据走）＋ **L3 不建账、实时问一次**。
**本报告即这两半的落地。**

---

## 2. 改动清单

| 文件 | 位置 | 内容 |
|---|---|---|
| `include/utils/disk_prefix_cache.h` | `MatchPrefixes` 声明（`CheckpointLengths` 之后） | 新增公开接口；注释里逐字引用业界原文 |
| `include/utils/disk_prefix_cache.h` | `DiskPrefixV4Store::MatchPrefixes` 声明 | 底层实现 |
| `src/utils/disk_prefix_cache.cpp` | v4 实现 | **一条 SQL**（`c.prefix IN (?,…)` + C++ 精确 `(prefix,length)` 对过滤） |
| `src/utils/disk_prefix_cache.cpp` | v3 实现 | 同样一条 SQL |
| `src/models/qwen3_5_persistent.inc` | `Prepare` 的候选收集段 | 模型侧由 `1+N` 条 SQL 改为**一次** `MatchPrefixes` |
| `src/models/qwen3_5.cpp` | 新增 `Qwen35LinearPrefixSnapshotGateTokens()` | **记账门**独立于 `interval` |
| `src/models/qwen3_5.cpp` | 记账门使用处 | 由 `interval` 换成 gate ⇒ 页对齐即可记账 |
| `src/models/qwen3_5.cpp` | 长预填循环 | **尾块在最后一个页边界切一刀** ⇒ 恰好一次 forward 结束在页对齐长度 |
| `evidence/tools/ssd_match_prefixes_probe.cpp`（新增） | — | T0 对拍探针 |
| `evidence/tools/ssd_match_prefixes_probe.build.sh`（新增） | — | 构建脚本 |

**为什么不用行值 `(prefix,length) IN (VALUES …)`**：该语法要求 SQLite ≥ 3.15，本仓用系统 sqlite（CLI 实测 3.53.2，但**未在链接产物上验证**）⇒ 改用**必然可用**的 `prefix IN (?,…)` + C++ 精确对过滤，仍命中 `checkpoints_prefix(kind,family,prefix,length)` 索引。

**为什么必须"记账门与块大小解耦"**：`GetChunkedPrefillSize()` 会把预填块钳成 `max(pageLen, min(base, interval))`。直接把 `SNAPSHOT_INTERVAL_PAGES` 16→1 会**连带把预填块 2048 压成 128**（8 块→125 块），每块各拷一份 ≈151 MiB 线性状态快照 ⇒ 实测净亏 3.6 倍（见 §5）。

---

## 3. 验收证据（4 项全过）

### 3.1 编译
`make -j36 fastllm_tools`，`BUILD-oneledger-20261005.log`：`error:` **0** 条、`MAKE_RC=0`、`[100%] Built target fastllm_tools`。

### 3.2 T0：`MatchPrefixes` 与旧"逐长度 ListCheckpoints"**逐条等价**

`build-rewrite/t0-match-prefixes/match-prefixes.log`：
```
[match-prefixes] all_rows=132 unique_pairs=132
[match-prefixes] old_path_rows=132 new_path_rows=132
[match-prefixes] VERDICT=PASS  两条路径逐条相同（132 条）
```
做法：用旧接口读全表取 `(length, prefix)` 候选对（132 对，全量非抽样）；旧路径逐对调 `ListCheckpoints` 取并集，新路径一次 `MatchPrefixes`；比较 `(key|identity|length|prefix)` 多重集。**不需 GPU、不需模型。**

### 3.3 T1 真机：命中长度回到真页对齐

`B2-RAW-20261005/NEW-VARIANT-server.log`（服务日志）+ `NEW-VARIANT-wallclock.txt`：

| 第 2 轮 | prompt | cached |
|---|---|---|
| ledger-ab 实验（16012 token 冷跑 → 续写） | 16269 | **16000** |
| `lookup:` 行 | — | `result=not_needed reason=memory_prefix_available memory_tokens=16000 candidates=0 … failed=0 stateless=0` |
| 快照拷贝次数 | — | **8**（失败版 127） |
| Turn1 / Turn2 端到端 | 16012 / 16269 | **10.453 s / 3.267 s** |

**同一批请求**（`output-ab-oneledger-20261005/oneledger/H/hit/server.log`，真命中路径），与**旧行为的实测值**对照：

| 请求 | prompt | 本版 cached | 旧行为 cached（实测） | 多命中 |
|---|---|---|---|---|
| a-12 | 4,102 | **4,096** | 4,096 | 0 |
| a-05 | 6,385 | **6,272** | 6,144 | **+128** |
| a-03 | 16,379 | **16,256** | 14,336 | **+1,920** |
| a-15 | 60,587 | **60,544** | 49,152 | **+11,392** |

旧行为来源：`evidence/machine-accept-20261001/t1-i256-a4/output-ab-H2.log`（父会话亲自复核过）。真页对齐值 = `floor(prompt/128)*128`，四个样本全部吻合。

耗时（H 命中路径，本版）：a-12 **2.2 s** / a-05 **2.3 s** / a-03 **4.7 s** / a-15 **14.9 s**。

### 3.4 输出逐字节一致性（本次**新增的必验项**）

`output-ab-oneledger-20261005/oneledger/compare.txt`：
```
verdict=PASS(字节级逐条一致 4 条 —— 最强证据)
H 命中观测=True  M 不命中观测=True
write_skipped 计入失败=0（{'H/warm': 0, 'H/hit': 0, 'M': 0}）  跳过口径=严格(strict, 默认)
一致 4/4 条
[一致] a-12 / a-05 / a-03 / a-15: H=d55b704f1348a1ee M=d55b704f1348a1ee bytes 9/9
COMPARE_RC=0
```
**为什么必验**：尾块切分改变了切块形状，而 `qwen3_5.cpp` 的多模态 chunk 对齐注释明确说"改 chunk 形状会改变 FP8/GDN 舍入" ⇒ 必须证明结果没变。

**如实标注**：`H 自一致(H1 vs H2)=None（可比 0 条）` 与 `样本量 n=0（下限 300）` 是**本次未跑 H2/答案级**，**不是"通过"**；本次最强证据是**第 1 层字节级一致 4/4**。

### 3.5 收尾（R10）
`8080=0、8081=0、python3=0、ftllm/make=0、GPU5-9 全 0 MiB / 0%`；项目外真 store `/mnt/nvme/ssd-prefix-cache-v4-fresh-1` 的 `inode/size/mtime` 未变。

---

## 4. 未取得 / 残余风险（如实）

1. **只做了两半中的"一次查询"与"本地账记全"**；**trie 节点"住在哪一层"标记**与 **L3 命中门槛 256 token + `below_l3_threshold` 观测**未做（用户未点名）。
2. **SGLang 的 256 token 门槛语义**：官方原文前半句已限定为"L1/L2 里没找到的那部分"，故门槛应作用在 `candidate.length - memoryLength`；此结论为**对原文的读解**，非实测。
3. **行值 IN 未测**：本版刻意回避，但如果将来有人改用行值写法，需先验证链接的 SQLite ≥3.15。
4. **T1 的并发/多请求场景未测**：本次只测了"串行两条"。
5. **失败版原始日志丢失**：`interval=1页` 那一版的 `run.log`/`server.log`（含 `snapshot recorded`×127 与 judge 判定）**被实验脚本覆盖**，只抢救回 `wallclock.txt`。教训：**同名日志目录必须"跑前先归档"**。
6. **未跑 H2**，故"H 自一致"这一层没有本次数据（见 §3.4）。

---

## 5. 失败方向与教训（防下一任重犯）

| | 失败版 | 本版 |
|---|---|---|
| 本地账记全的手段 | 把 `SNAPSHOT_INTERVAL_PAGES` 16 → 1 | **不动 interval**；新增独立**记账门** + **尾块页边界切分** |
| 预填块 | 2048 → **128**（8 块 → **125 块**） | **2048**（8 块 + 1 个残段） |
| 快照拷贝 | **127 次** × ≈151 MiB | **8 次** |
| T1 实测 | Turn1 **19.773 s** / Turn2 **14.572 s** | Turn1 **10.453 s** / Turn2 **3.267 s** |
| 结论 | **净亏 3.6 倍，已回退** | 净赚 |

**教训**：**"改一个参数"可能经另一个函数（`GetChunkedPrefillSize`）放大成完全不同的行为**。动手前必须把该参数的**全部消费者**找出来（本次是 S1 子代理先警告、我仍上机验证，才拿到定量结论）。

---

## 6. 回退

```
git restore -- include/utils/disk_prefix_cache.h src/utils/disk_prefix_cache.cpp \
                src/models/qwen3_5_persistent.inc src/models/qwen3_5.cpp
```
两个新探针文件是**纯新增**，删除不影响产品（删除需另行批准）。

---

## 7. 复现命令

```bash
R=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
# ① T0 对拍（无 GPU，秒级）
bash $R/evidence/tools/ssd_match_prefixes_probe.build.sh
$R/build-rewrite/t0-match-prefixes/ssd_match_prefixes_probe \
  $R/build-rewrite/t0-load-split/store \
  f16a0e0d30f7f478e5d4a59fde2f618232a544ca52b8103c1c49127ac80a4507
# ② T1 真机：账本 A/B（约 2.5~4 分钟，自带收尾）
bash $R/build-rewrite/ssd-throughput-v4/ledger-ab-20261005/run-ledger-ab.sh
# ③ 输出逐字节一致性（约 10~20 分钟，自带收尾）
PY=/home/sy/miniconda3/envs/fastllm5/bin/python3
T=$R/evidence/tools/ssd_output_ab.py; RD=$R/build-rewrite/ssd-throughput-v4/output-ab-oneledger-20261005
$PY $T --build-requests --run-dir $RD --tag oneledger
$PY $T --phase H        --run-dir $RD --tag oneledger
$PY $T --phase M        --run-dir $RD --tag oneledger
$PY $T --compare        --run-dir $RD --tag oneledger
```
