# SSD 前缀缓存「命中路径延迟」最终方案（定稿 v6）

> **批准来源**：用户 2026-10-05「批准把方案落盘」。
> **本文性质**：**方案定稿 + 其全部依据**（自洽，不需要再看对话）。凡属推算/未取得的地方都显式标注，不得当已知用。
> **前身**：`ISSUES-20261005-SSD-HIT-PATH-LATENCY.md`（问题清单，§0–§26）、`T0-LOAD-SPLIT-MEASURED-20261005.md`（T0 实测记录）。

---

## 1. 问题（用户可见现象）

用户 2026-10-05 实测反馈：**发请求后 GPU 空闲一段时间才开始计算**（多轮复现）。

实测定位（服务自己打的计时，两种场景）：

| 场景 | 卡在哪 | `load_ms` 实测 |
|---|---|---|
| SSD 命中（第 1 次请求） | `Import` → `reader.Load()`（`qwen3_5_persistent.inc:2798`） | **7939.7 / 8056.3 / 8145.8 / 7768.1 / 7521.2** |
| 内存命中（之后每次请求） | `Capture` → `adopt` → `inherited->Load()`（`.inc:1572`） | **7370.3 / 6736.6 ms**（`adopt_begin→adopt_done`） |

两处都是同一个函数 **`DiskPrefixCache::ReadSession::Load`**（`src/utils/disk_prefix_cache.cpp:1847`）。期间 GPU5-9 利用率 0。

**两条路各只有一次 Load，不叠加**（已验证，`.inc:1455`）：SSD 命中路径 `Restored()` 在 `ssd_loaded_len>0` 时**整段跳过** adopt；内存命中路径才走 adopt。

---

## 2. 病灶（实测）

对目标检查点（`key=bbe51e48212c7be4419da3c666150bdbce649f22a29082fafbb17a5054f679d9`、`identity=efeae2631b7e6dd54c4cda59a14632b567783cc913eb610aee2155104066091e`、`length=14336`、`block_count=56`）做的**只读 T0 探针实测**：

| 量 | 实测值 |
|---|---|
| 唯一对象 | **520 个 / 593,686,144 B（566.2 MiB）** |
| 不同 OBJECT_BATCH 记录 | **82 条** |
| `Load` 期间 `rchar`（用户态口径） | **3,513,920,096 B = 3351.1 MiB ⇒ 5.919×** |
| 其中真实读盘 `read_bytes`（冷跑） | **637,485,056 B = 608.0 MiB**（＝那 82 条不同记录的 payload） |
| 记录读取次数（`rchar` ÷ 记录均长 7.52 MB） | **467 次**（本该 82 次） |
| store 级 `Load` | 热 **3899.0 ms** / 冷 4241.6 ms |
| **完整 `ReadSession::Load`** | 热 **5606.0 ms** / 冷 5972–6039 ms |
| 复刻 `ReadSession::Load:1860` 的重复 SHA256+装载 | **中位 1525.2 ms**（6 样本，371.2 MiB/s） |
| 缺页 / 最大 RSS | 655,078 次 / 1.12 GiB |
| 三重口径对账 | 探针 `object_bytes` ＝ 只读 SQL 复算 ＝ `593,686,144`，**误差 0** |

**耗时构成（实测）**：`完整 5606.0 = store 3899.0 + 重复SHA 1525.2 + 块链/JSON/kv重建 181.8 ms`。

**★ 反直觉且已实测**：重复读**没有重复打盘**（冷跑 `read_bytes` 仅 608.0 MiB，热跑为 0），成本全在**用户态**：3.35 GB 的 `pread` 拷贝 + 多层 memcpy + 65.5 万次缺页。⇒ 优化前必须把 `rchar`（用户态口径）与 `read_bytes`（块设备口径）**分开看**。

---

## 3. 依据：六项前置调研（A–G）

### 3.1 A ｜那条约 0.9 GB/s、20–23 GB 的读是谁在读 —— **已验证：是启动自检**

* **来源**：子代理 `b2b5306a`（实机单次探针，inotify + 逐线程 `/proc/<tid>/io` + `/proc/<pid>/fd` 抓取），父会话独立复核。
* **实测**：读的是 `store/v4/control.log`；两个工作线程（TID 38812 Δrchar 13.93 GiB / TID 38809 6.54 GiB）；**临时 fd、定位读、pos 恒为 0**；inotify 在该文件上 **211–222 次/s**；同时监视的模型目录 `layers-*.safetensors` **ACCESS=0**；窗口 22.25 s 内 `rchar +20.46 GiB`（页缓存命中 94.5%）；观测期内进程 `rchar` 从 69.19 GB 涨到 298.76 GB（**+229.6 GB**）。
* **代码路径（父会话逐行核对）**：`DiskPrefixV4Store` 的自检循环
  `src/utils/disk_prefix_cache.cpp:5899-5917`：`for (const auto &row : rows) { ... loaded = Load(row.key, identity, objects, error); }`
  —— **每个检查点各跑一次「完整 Load」**；`SelfCheckLimit()`（`:5598`）默认 **0 ＝ 不设上限（全量）**。
  启动点在 `qwen3_5_persistent.inc:940-948`：`std::thread([selfCheckStore](){ selfCheckStore->SelfCheckStorage(); }).detach();`，门槛是 env `FASTLLM_PREFIX_CACHE_SELFCHECK` 非空。
* **用户部署确实开着它**：`evidence/machine-accept-20261001/SSD-CACHE-DEPLOY-LATEST.sh:31` → `export FASTLLM_PREFIX_CACHE_SELFCHECK=1`；验收链 `evidence/tools/run_one_session.sh:28` 默认也是 1。
* **量级（推算 + 观测支持）**：按 §3.3 的 93 个 live 检查点数据，全量自检 **实读 644.4 GiB（≈692 GB）**、按代码注释的 **3.55 s/检查点** 约 **330 s**；A 只观测到 229.6 GB（≈1/3）就被停服掐断 —— 数量级自洽。
* **历史**：这就是 `EXPERIENCE-20261005.md:414` 记的「195 秒悬停真因」。2026-10-04 只把它**挪到后台线程**（`:929-938`），**230 GB 的读与对请求的争抢从未被治理**。
* **未取得**：`strace -c` 与 pread 偏移（`PTRACE_SEIZE: Operation not permitted`，`yama ptrace_scope=1`）；请求窗口内的文件级直接抓取（inotify 窗口都在请求之后，"同线程/同速率/同读法"属**强推断**）。

### 3.2 B ｜P7「非阻塞恢复」可行性 —— **已验证：可行，但不是小改**

* **来源**：子代理 `4428a6f3`（只读走查）。
* `Prepare` 的整段（查表 → 读盘 → 分配 GPU 页 → H2D/转 dtype → 改模型状态 → 发布快照）都在**持 `dictLocker` 的唯一调度线程**上同步跑完（`basellm.cpp:1722 → 1927 → 2515`；MTP 路 `qwen3_5.cpp:23808 → 23228 → 24226`）；`forwardLocker` 在 Prepare 期间不持有。
* **有先例可抄**：两调度器外层 `while(true)` + `orders` 每轮重建；`prefillPageCapacityBlocked` + `continue`（`qwen3_5.cpp:24054-24055`，注释 *"Keep the prefill pending until that request releases its cache"*）。
* **没有**现成挂起/重试机制（`isBlockReadPending` 全仓 **0 命中**）；`Prepare` 是 `void` 且置一次性位 `ssd_lookup_done`（`.inc:2668`）。
* **两份实现必须同步改**：通用路 `basellm.cpp:1925-2237` 与 MTP 路。
* `releaseAndReinitRequest`（`qwen3_5.cpp:22813-22826`）会 `intParams.clear()` ⇒ 必须保护"在途"标志。
* **量级（推断）**：4–6 函数、3–4 文件、**约 150–400 行**。
* **风险**：CUDA 线程上下文/stream；后台线程不得裸读 `ctx`；GPU 页租约可能重复释放/泄漏；快照发布顺序（先 `Import` 发布 + 置 `ssd_loaded_len`，再 `Query/Restore`）；`.lease` 必须活到字节用尽。

### 3.3 C ｜5.92× 是否普遍 —— **已验证：不普遍（我此前引用的样本偏低）**

* **来源**：子代理 `8151feeb`（只读 SQL + control.log 只读 seek，结构模拟全部 **93 个 live 检查点**）。
* **口径校验**：同一模拟对 T0 的 key 得 **467 次 / 3,513,020,416 B / 5.9173×**，与 T0 实测**逐字节一致** ⇒ 口径确认。
* **放大随规模单调上升**：

| len | 2048 | 4096 | 8192 | 14336 | 16384 | 32768 | 63488 |
|---|---|---|---|---|---|---|---|
| 放大（中位） | 3.171 | 4.179 | 5.056 | **5.814** | 5.970 | 6.517 | **6.837** |

  全局：min **3.150** / p25 5.866 / **中位 6.455** / p75 6.689 / max **6.837**。
  ⇒ **5.92× 只是 length=14336 里一个样本、且是该长度 4 个中的最大值、低于全局中位**；生产按"最长可命中"取值时会落在 **6.5–6.8×，比我说的更高**。
* 检查点分布：93 个 live、31 个长度（2048…63488，步长 2048），多数长度各 3 个。
* 记录规模：每检查点平均记录 7.28–7.83 MiB（中位 7.33）；每记录对象数 3.83–6.98（中位 6.67）；记录 physical 的 p50 = **8.004 MiB**（模式＝满 8 对象）。
* **W-4 分规模收益**（省字节＝实读 − 唯一记录；ms = 省 MiB / 958 MiB/s）：

| len | 2048 | 14336 | 32768 | 63488 |
|---|---|---|---|---|
| 省 | 391 MiB | 2671 MiB | 6207 MiB | 12087 MiB |
| ≈ms | **408** | **2788** | **6479** | **12617** |

  **不存在收益接近 0 的规模**（最小规模也占其记录读的 68%）。
* **口径更正**：任务里说的「记录 payload 635,936,768 B」实为 **physical（4096 对齐）**；真实 payload = **635,660,348 B**（差 276,420 B），不影响结论。
* **未取得**：每个检查点的真实 `rchar` 未逐点实测（本次为校准过的模拟）；958 / 461 MiB/s 未复测。

### 3.4 D ｜业界读回是否校验数据字节 —— **已验证 3 家 / 未取得 1 家**

* **来源**：子代理 `1d2f9aeb`（jsDelivr 直读 + 用户本机 pin 的工作区副本双源交叉；`raw.githubusercontent` 不可达）。

| 家 | 读回是否校验数据字节 | 落盘是否写校验和 | 粒度 | 失败处置 |
|---|---|---|---|---|
| **vLLM** FS tier（`vllm/v1/kv_offload/tiering/fs/io.py:133-161`） | **只校验长度**（短读＝腐败；`os.remove` 后 `raise OSError("Short read…")`） | **不写**（tmp + `os.replace`） | 文件=chunk、取回=block（offset 对齐） | 删文件 + `mark_miss` 重算 + partial keep（`manager.py:303-306`） |
| **vLLM** 旧 offloading connector（`worker.py:286-288`） | 无（`assert transfer_result.success`，假定不失败） | 不写 | — | **无失败分支** |
| **LMCache**（`fs_l2_adapter.py`、`csrc/storage_backends/fs/connector.cpp`） | **只校验长度**（`readinto` 填不满＝未命中） | **不写**（tmp + 原子 rename） | 一对象一 `.data`，**粒度一致** | 读不满＝未命中 |
| **SGLang** HiCache 文件后端（`hicache_storage.py:475-497`） | **只校验长度**（短读→IOError→miss） | **不写**（raw bytes + rename） | page 粒度，一致 | 仅短读→miss |
| SGLang `nixl` **传输层** | 有 `req_checksum="required"`（非落盘层） | 不适用 | 传输粒度 | 由 NIXL 处理（**部分验证**） |
| **TensorRT-LLM** | **未取得** | — | — | — |

* **关键区分**：四家 key/文件名里都有"哈希"，但 vLLM 的 block_hash（`base.py:33` 只是切片）、SGLang 的递归前缀哈希、LMCache 的 `chunk_hash`（官方 `fault_inject.md` 自称 content-addressed）**都是寻址用的键，从不对读回字节重算比对** ⇒ **不能当完整性校验**。
* **TRT-LLM 未取得的原因**：main 分支全库 `spill` **0 命中**；其 KV 外存是**接口**（`_torch/pyexecutor/connectors/kv_cache_connector.py`），实际落盘交给外部 connector（如 LMCache）。
* **对我们的意义**：我方读回**逐对象 SHA256**（实测 1525 ms/遍）是**比三家都严**的做法；业界的完整性模型是「**原子改名＝可见即完整 + 短读即丢弃重算**」。
* **★ 补：业界有没有「启动期/打开期全量完整性审计」—— 2026-10-05 查实（子代理 `ca986817`，四家逐家穷举 + 附搜索范围与关键词）**

| 家 | 启动期/打开期全量审计 | 它的实际做法 |
|---|---|---|
| **vLLM** | **未发现** | 只**取用时**查：短读＝损坏 → `os.remove` 删掉坏文件 → `mark_miss` → 重算（`fs/io.py:150-160`、`csrc/fs_io.cpp:102-107`、`fs/manager.py:299-306`） |
| **SGLang** | **未发现** | 打开期只 `os.listdir` **列文件名**进元数据缓存（**不读内容**，且 `SGLANG_HICACHE_FILE_BACKEND_ENABLE_METADATA_CACHE` 默认 False）；取用时只查长度/存在性；后台只有**水位淘汰清理**（`hicache_storage.py:424-435/483-497`、`lru_file_evictor.py:101-115`） |
| **LMCache** | **有 —— 但只在两个「非默认、需显式配置」的后端，且都只到元数据/头一层**：① **GDS** 打开期 `_scan_metadata()` 全扫所有 `gds_paths`、读**每个 `.metadata`（仅 4 KB 头）**重建索引（`gds_backend.py:377-415/461-500`；官方文档 `gds.rst:134` *"on startup the backend scans **all** configured paths"*）；② **RawBlock** `__init__` 里 `load_checkpoint_on_init`（默认 true）+ checkpoint payload **CRC32**（`core.py:2186-2204`）+ `meta_verify_on_load`（默认 true）**全量逐条 slot-header 校验**（`core.py:2473-2474/2519-2552`，原文 *"Drop recovered entries whose slot headers do not match metadata."*）。**默认的 LocalDisk/CPU/Remote 未发现**；**两者都【不校验 KV 数据体】**。启用门槛：GDS 需 `gds_path` 非空（`config.py:336` 默认 None）；RawBlock 需 `device_path` + `persist_enabled=true`（`raw_block_l2_adapter.py:360-367`） | 见「LMCache 更正」条目（上游默认分支是 **dev**，`main` 不存在） | `gds_backend.py:377-415/461-500`（注释自述 *"only run it once on startup, this is still **not super scalable**"*）、`local_disk_backend.py:120-216/799-831` |
| **Dynamo KVBM** | **未发现** | 磁盘层是**临时文件 + 进程退出自动删除**，无目录枚举/索引恢复/内容校验；`checksum.rs` 只在 `#[cfg(all(test, feature = "testing-kvbm"))]` 里（`lib/memory/src/disk.rs:42-163`） |

* **对我们的意义（把上面那条"比三家都严"的边界说清）**：我方 `SelfCheckStorage()` **每次起服把每一个检查点完整 `Load` 一遍**（实读 **≈692 GB**、约 **330 s**），**四家都没有这种做法**。它是我方为**验收门⑦**（"已发布==可恢复"）自己加的**证据手段**，被写进生产部署脚本后才变成常态开销。
* **两家顺带挖到的坑（供参考，不对标）**：①SGLang 的短读 `IOError` **未被捕获**（抛穿 prefetch 线程），且**既不删坏对象也不 mark miss**；②LMCache LocalDisk 后端短读**静默**（`f.readinto` 的返回值都不检查）。
* **未取得/边界**：vLLM·SGLang·Dynamo 的"启动期全量**内容**审计"是**穷举后未发现**（不是"查到某处写明没有"）；搜索范围与关键词见子代理报告。
  **LMCache 经更正后是「有，但只到元数据层」**（GDS 元数据全扫 + RawBlock checkpoint CRC32 + 全量 slot-header 校验，**均为非默认/需配置**）⇒ **绝不得简化为"业界都不做"**。
  LMCache 仍未取得：① GDS 扫描异常**同步阻止启动**的执行路径证据；② 对持久化 KV **数据体**的全量 checksum；③ 检出坏对象后**从持久化存储删除**的证据。

* **★ 补（2026-10-05，子代理 `896ae57b` 对 7 家完整源码树逐文件穷举；父会话**亲自抓取** Dynamo 原文复核）：读回「校验哈希的并行/分片 ＋ 校验与 I/O 重叠 ＋ 校验池」—— 这是 **Track D 的对标结论**，写死防下一任 AI 重开**

| 系统 | 并行/分片校验哈希 | 读回字节校验 | 校验与 I/O 重叠 | 校验池（默认并发度） |
|---|---|---|---|---|
| **vLLM** | 无 | **无此项（不做读回字节校验）** `io.py:133-160` | 无 | 无；`DualQueueThreadPool` 是 **I/O 池** `manager.py:115-116` 默认 16+16 |
| **SGLang** | 存储路径无；有 **GPU 并行 Adler-32**（卡内 KV canary，非存储读回）`adler32_checksum.cuh:1-3` | **无此项** `hicache_storage.py:475-497` | 读回路径无 | 无校验池；`MultimodalHashExecutor` 默认 **2** `hash_executor.py:38`（多模态 feature hash） |
| **LMCache**（分支是 **`dev`**，`main` 不存在） | 无 | **有，opt-in ＋ 单线程**：`audit_connector.py:251-253/298-340` SHA-256；另 `encoded_kv.py:371` CRC32 | **无**（先 `await get()` 再算） | 无 |
| **Dynamo / KVBM** | KV 路径无；有 **rayon 并行 blake3**（对象是**模型文件**）`checked_file.rs:225-231` —— 父会话亲抓原文：`if filesize > 128_000 { // multithreaded. blake3 recommend this above 128 KiB. hasher.update_mmap_rayon(path)?; }` | **生产路径无此项**（`checksum.rs:4-7` 明示 test-only，全仓仅测试引用） | 无 | 无 |
| **Mooncake**（额外） | 无 | **有，默认关**：`MOONCAKE_STORE_CHECKSUM` 默认 false（`client_object_checksum_config.cpp:11-18`）；`VerifyObjectChecksum` **串行** CRC32C（`client_service.cpp:1347-1370`） | 无（先 D2H 8 MiB 暂存再算） | 无 |
| **3FS**（额外） | **有，离线审计批并行**：`Checksum.cc:88-91/139-144`，`--batch` 默认 **8**（`:31`） | 有（审计路径，可选 MD5） | 无 | 用 `folly::getGlobalCPUExecutor` |

* **Track D 的对标结论（写死）**：
  * **「KV 读回 ＋ 逐对象校验 ＋ 并行」这个功能：核过的 7 家全都没有** ⇒ **无成熟方案可抄**。
  * 真·并行校验哈希只有 **3 处**，且**都不在 KV 读回路径**：Dynamo（模型文件）、SGLang（卡内 canary）、3FS（离线审计）。
  * 做读回字节校验的两家（LMCache / Mooncake）**都是 opt-in ＋ 默认关 ＋ 单线程**。
  * 四家**都无"校验专用线程池"**、**都无"校验与 I/O 重叠"**；vLLM 的 `n_read_threads=16` 是 **I/O 池**（照抄会**优化错对象**：我们瓶颈是 CPU 哈希，`read_bytes` 只有 608 MiB ≈ 0.3 s）。
  * ⇒ **若要对标业界，正确做法是「不读回那遍校验」**（vLLM/SGLang/Dynamo-KVBM 生产路径都不做）；**若非要做快，唯一可抄的是间接样板**：Dynamo `checked_file.rs` 的"阈值触发 rayon 并行" ＋ **我方写路径已有的哈希池**（实机 `workers=8`；本机 8 进程 SHA 实测 3.0 GB/s ≈ 6.5×）。
  * **★ 判定（用户 2026-10-05 令）：Track D 不做。**

### 3.5 E ｜写侧/门槛开关真值 + adopt 频率 —— **已验证（含 5 处不一致）**

* **来源**：子代理 `ad6994e5`（只读；计数一律 `grep -o … | wc -l`）。

| 开关 | 实现位置 | 默认 |
|---|---|---|
| `WriteMinReuse()` | `.inc:**209-216**`（**不是** `:207-208`——那里是 `WriteMinContextTokens()`） | **0（关）**；`parsed > 1 ? parsed : 0` ⇒ **只有 =2 才开** |
| `MinCacheContextTokens()` | `.inc:184-192`（消费点 `:2660` 读侧 / `:1672` 写侧 / `qwen3_5.cpp:10245-10251` 快照入口） | **0（关）** |
| `CheckpointInterval()` | `.inc:100-107` | 1024 ✅ 与注释/帮助串一致 |
| `CheckpointJobsLimit()` | `.inc:109-116` | 2 ✅ |
| `RequestedWriteWorkers()` | `.inc:455-462` | 4 / max 16 ✅ |
| `HostLimit()` | `.inc:81-89`（基 `:64-80`） | **注释/帮助串说的 [2048, 8192] MiB 上限不成立** |

* **★ host 上限实测反证**：`build-rewrite/ssd-throughput-v4/user-test-256k-a1/server.log` 的 `prefix_cache_host_limit_mb=-1`（自动，未显式设），而 watermark 行 `host_limit=**26998734848 B = 25748 MiB（25.14 GiB）**`；`manual16k/server.log` 同为 `-1`、`host_limit=26755465216`（25516 MiB）。实现里 `gpuFloor` 分支用的是**未被夹**的 `usableCeiling`。
* **adopt 触发频率（已验证）**：冷请求（`cacheLen=0`）不走；**内存命中路径走**；**SSD 命中路径不走**。394 份日志里 trace 只在 `CAPTURE_TRACE=1` 时打印 ⇒ **只有 n=2 可测**（7369.9 / 6736.5 ms）。
* **M / C 实际取值：未取得**（无任何打印）。
* **`WRITE_MIN_REUSE=2` 打开后的实测：未取得**（全仓只有计划；394 份日志里 `write_gated=0`、`retrieve_gated=0`）。
* **`MIN_CONTEXT_TOKENS` 打开后的命中率变化：未取得**（只有快照条数 12→0 与短请求耗时 +22.0%/+10.4%/+4.1% 的口径）。

### 3.6 G ｜W-4「按记录分组读」改动安全性 —— **已验证：两条硬约束**

* **来源**：子代理 `660ddf81`（只读）。
* **硬约束 ①：输出顺序不可改。** 路由 B（chain）顺序无关（`state["kv"]` 来自链序；`v4Objects` 是按摘要建的 map；`Import` 用 `std::map<int,…> bundlesByBegin`）；但**扁平（ObjectList）路径的 `objectBytes` 顺序是被测试断言的可观察契约**，至少 **12 处**多对象下标断言：`test/basic/test_disk_prefix_store_v4.cpp:101 / :124 / :138 / :1354-1355 / :1377 / :1415-1416 / :1458 / :2171 / :2468-2469 / :2505 / :2598-2600`。
  ⇒ **W-4 只能对 I/O 去重，输出严格保持原请求顺序**（先收请求序列 → 按记录读一次 → 再按请求序回填）。
* **硬约束 ②：逐对象摘要校验绝不可省。** `test_disk_prefix_store_v4.cpp:684` 断言 `loadError == "v4_object_checksum"`（用例 `:604-686` 故意破坏盘上 payload）。省掉不只是测试红，**最坏是静默返回坏字节被模型采用**（数据正确性事故）。
* **三条必须原样保留**：`pushObject` 的 **2 s 有界重试**（`disk_prefix_cache.cpp:4628-4648`）；`fetched` 的"已取回＝空串"契约（`:4663-4666` 的 `continue` 依赖它）；**missing 标签按首次请求点记录且 refs 优先**（refs→`v4_block_chunk_missing`，块对象→`v4_block_missing`）。**扁平分支现在没有重试，不要给它加。**
* **实现落点**：批量 SQL 照抄写路径 `:4282-4292`（500/批），改成 `SELECT hash,offset FROM objects WHERE hash IN (…)`（offset 是第 2 列，对齐 `ObjectBytes:3603` 的 `query.Number(2)`）；`DecodeObjectBatchPayload`（`disk_prefix_format_v4.cpp:550-567`）可直接复用；**必须"读完一条记录 → 抽完该记录所有需要的对象 → 再读下一条"**（`V4ReadRecordCached:2410` 是 thread_local 单槽）。
* **错误串契约**：`v4_object_checksum`（`:684`）、`v4_object_missing`（`:1630`）、`v4_block_missing`（`:3258`）、`v4_root_missing`（`:113/:1764/:1772/:3239`）。
* **顺序敏感断言 → 建议**：分组只做 I/O 去重、输出保持原请求序；**不要**把扁平分支也按 offset 排序输出。
* **未取得**：「75 处调用方」精确复现（子代理按非注释行计数 = `store_v4` 65 行含 11 行 `reader.Load` + `hostlimit` 5 行 + 探针 1 处，与 66/6 有出入，未逐条对齐）。

---

## 4. 方案

### 4.1 主轨（Track A —— 治那 8 秒，全部有实测靶子）

| 步 | 改什么 | 实测靶子 / 收益 | 硬约束 | 回退 |
|---|---|---|---|---|
| **A1 = P2** | `DiskPrefixV4Store::LoadWithIdentity`（`disk_prefix_cache.cpp:4575-4685`）改成**按记录分组读**：批量 `SELECT hash,offset … IN(…)` → 按记录顺序读，**一条记录只读一次**、只解一次 region | `rchar` **3351.1 MiB → 约 606.5 MiB**；记录读 **467 → 82 次**；拷贝 14.06 GB → 1.91 GB；缺页 65.5 万 → 约 12 万 ⇒ **−2.2~−2.5 s**（按实测分量推） | **输出保持原请求序**；**逐对象摘要保留**；保 2 s 重试与 `fetched` 语义；missing 标签 refs 优先；扁平分支不加 retry | `git revert` 单提交 |
| **A2 = P3** | `Load`/`LoadWithIdentity` 增加"对象哈希"出参（`ObjectEntry.hash` 已现成，`disk_prefix_format_v4.h:134-139`）；`ReadSession::Load:1860` 用返回哈希，不再 `Digest(bytes)`。**旧两个重载保留为薄包装** | **−1525.2 ms（实测）**；零完整性损失（同一份字节几微秒前刚在 `:3620` 校验过） | `ObjectBytes` 签名不动（另 6 处调用方只要 bytes）；两个重载**必须成对新增**（非 const 左值会静默走旧重载） | `git revert` 单提交 |
| **A3 = P5a** | 删 `disk_prefix_cache.cpp:1907-1908`（v4 下 `state->allowed` 是死代码，v4 在 `:1945` 提前 return） | 毫秒级 | 零风险 | 同上 |
| **A4 = P5b** | `adopt` 循环加上界：失败 key 去重 + 候选数上限 + 每次 adopt 打一行 trace（`attempt=%d M=%zu` / `C=%zu`） | 防最坏情形（`3×(1+M)+C` 现无上界；147456/1024 下 C 可达 ~143） | 只加上限与日志 | 同上 |
| **A5** | **治理启动自检**（§3.1）：生产不设 `FASTLLM_PREFIX_CACHE_SELFCHECK` / 设 `SELFCHECK_MAX=N` / 降优先级；**A1 落地后自检读量顺带从 644.4 GiB 降到 110.9 GiB（−83%）** | 每次起服省 ≈533 GiB 读 + 约 2/3 的核时 | 会丢门⑦的"已发布==可恢复"证据 ⇒ 需保留至少一次带自检的验收 | env 改回 |

### 4.2 次轨（Track B —— 把时延移出用户可见范围）

| 步 | 改什么 | 收益 | 依据 |
|---|---|---|---|
| **B1 = P4** ✅**已完成 2026-10-05** | **清单-only adopt**：`adoptFrom` 只读 root 状态 + 56 个块对象（2.5 MB），跳过分片 payload；会话标记 manifest-only，误调 `ReadMany` 即 fail-closed。**配套：`requireObject` 存在性校验**（保住"父分片可读"的 fail-closed 证明——**不能推迟到提交侧**，否则失败表现为 `write_skipped` 丢点）；`.lease` 照旧。<br>**实测**：库 `ae831140…`；T0 清单-only 返回的 `state.dump()` 与全量**逐字符相同**（`73cb4b86…`）、对象 520→57、rchar −91.8%；T1 真机 `adopt_begin→adopt_done` **2974.9 → 668.8 ms**、**复用请求 GPU 窗口 4.231 → 1.973 s**、纯空闲 **2.515 → 0.459 s**；负例注入（删光载荷对象）两口径都在同一 hash、同一步报 `v4_block_chunk_missing`。<br>报告：`B1-MANIFEST-ADOPT-20261005.md` | 原预测「7370.4 ms → ≤0.45 s」**偏乐观**：实测最终 **0.6688 s**（剩余是 ChainBlocks 56 次点查 + 448 个 bundle 的 JSON 拼装 + 有界重试本身） | §3.4 vLLM「not user-facing」；`state->inherited` 全仓从未被解引用 |
| **B2 = P7** | 读侧查询改**非阻塞**（未就绪即 pending / 按 miss），请求侧 park + 重试 | 把 A 之后剩下的时延变成非用户可见 | §3.2：150–400 行、**两条调度路径**、需新增在途状态位 ⇒ **排最后** |

### 4.3 写侧轨（Track C）

| 步 | 改什么 | 状态 |
|---|---|---|
| **C1** | `WRITE_MIN_REUSE=2`（零代码，`.inc:209-216`） | **零实测数据**（§3.5）⇒ 必须先 T1 短跑量"写量/命中率/写尾巴" |
| **C2** | `MIN_CONTEXT_TOKENS` | 命中率影响未取得 ⇒ 同上 |

### 4.4 明确作废（防下一任 AI 重开）

* **合并 SQLite 点查**：实测 **2.1 ms**（520 次 × 4.05 µs），占 8.15 s 的 0.03% ⇒ **作废**
* **描述符轻量筛候选**：本次卡顿是**唯一一次成功的 Load**，筛子一次都不会执行；且 `Descriptor` 只查两张投影表（`disk_prefix_cache.cpp:4764-4770`），**证明不了对象在** ⇒ 对本次 0 收益
* **减少恢复量**：页已按 `minCachedPages` 截断，不存在"恢复了用不到"（`ISSUES…` §26 P-d）
* **合并重复逐层调用**：上限仅毫秒（§26 P-e + 实测 41 ms）
* **批量/异步拷贝**：`copy_ms ≤3.8 ms`（§26 W-D1）

---

## 5. 判据与红线

**T0（秒级、无 GPU、复用现成探针）**
```
$D/ssd_load_split_probe $D/store $KEY $ID 1 cold
$D/ssd_load_split_probe $D/store $KEY $ID 1 warm $FAM
```
判据：**`rchar` ≤ 650 MiB**；**完整 `ReadSession::Load` 热跑 ≤ 2000 ms**。

**T1（压缩短跑 1–2 分钟）**：GPU 0% 空闲窗口消失；`write_skipped=0` / `degraded=0` 不变；请求窗口 `rchar` 从 23 GiB 量级降到 ≤2 GiB（自检治理的判据）。

**红线（不许碰）**：缓存字节零偏差 —— 逐对象摘要（`ObjectBytes:3620`）、门⑦ SELFCHECK、离线深审。A1 只改**读取顺序与缓冲复用**，不动盘上格式、不动校验语义。

---

## 6. 回退

* 每步单独提交 → `git revert <sha>`
* 库备份：`build-rewrite/restore-probe-backup-20261005/libfastllm_tools.so.frozen`
* 当前库 `c82282b1a9397b99d01f28174fadf3a870daf2e97de4c31dc27640197130349f`；HEAD `4aa8d49734ab4401ec337aab7315b5d165bb667f`
* 基线：`build-rewrite/BASELINE-FROZEN.json`（`--check` 必须 `BASELINE OK`）

---

## 7. 如实更正（我一轮里说错过的 5 条，必须留档防重犯）

| 我曾说 | 实际 |
|---|---|
| 「业界读路径根本不做 SHA 校验」 | **当时没有证据、是我编的**；后来查实 3 家确实只查长度。**同一说法，无证据时是违规，有证据时才是事实** |
| 「重复读盘 2743 MiB ≈ 2.86 s」 | **错**：页缓存吸收了，冷跑 `read_bytes` 只有 608.0 MiB |
| 「5.92× 是代表值」 | **错**：全局中位 6.455×（3.150–6.837） |
| 「每请求约 0.9 GB/s 的背景流」 | **错**：每次起服触发一次、持续数分钟 |
| 「读的量级像模型权重」 | **错**：是 store 自己的 `control.log`；模型目录 `ACCESS=0` |

---

## 8. 未取得（不得当已知）

1. `adopt` 的 `M`/`C` 实际取值（无打印；需加 trace）
2. 未开 `CAPTURE_TRACE` 的 run 里 adopt 次数（仅 n=2 可测）
3. `WRITE_MIN_REUSE=2` / `MIN_CONTEXT_TOKENS` 打开后的**命中率**变化
4. `strace -c` 计数与 pread 偏移（`ptrace_scope=1` 禁止）
5. 每个检查点的真实 `rchar`（本次为校准过的模拟）
6. 958 / 461 MiB/s 未复测
7. TensorRT-LLM 的读回校验口径
8. A1 落地后的**生产端到端数字**（必须 T0/T1 复测）

---

## 9. 待用户拍板（不擅自决定）

1. **读回校验是否保留**：业界三家只查长度；我方逐对象 SHA 实测 1525 ms/遍。改成业界模型会碰"字节零偏差"红线 ⇒ **给证据，等决定**
2. **启动自检的处置方式**（A5 四选项）
3. **R11 的 5 处注释/帮助串不一致**是否需要当场修（见 `ISSUES…` 与 `EXPERIENCE.md` 对应条目）

---

## 10. 「能对标业界」15 项全清单（★ 用户令 2026-10-05 落盘）

> **用户原话**：「全部能够对标的都要落盘记录下来，**特别是不在当前方案中的**，后续我要**逐一审查**，**不在当前方案中的批准了才能做**」。
> 标记：**✅IN** ＝ 已在第 4 节方案里（可先做）；**★OUT** ＝ **不在当前方案中，须用户逐项批准后才可做**。
> 「能对标」的判断依据是业界一手原文；正面/负面影响与优缺点均如实列出，**"能对标"≠"应该做"**。

| # | 维度 | 业界成熟做法 | 当前方案 | 对标后的正面 | 对标后的负面 | 优点 | 缺点 |
|---|---|---|---|---|---|---|---|
| 1 | **启动期全量审计** | 四家都不做**全库内容**审计；LMCache 有两个**非默认**后端做**元数据层**全扫（GDS 元数据 / RawBlock checkpoint CRC32 + slot-header） | **✅IN** §4.1 **A5** | 每次起服省 ≈692 GB 读 + ≈330 s 核时；第一个请求拿回 ≈2.2 s | 失去"提前发现不可恢复存档"；门⑦证据只在验收那次有 | **零代码、立刻见效、秒级可逆** | 将来若"写坏了但未被读到"只能等真命中才暴露（**fail-closed，不给错数据**） |
| 2 | **请求路径不阻塞** | vLLM「not user-facing」；SGLang `best_effort`+线性超时；TRT `isBlockReadPending` | **✅IN** §4.2 **B2**（排最后） | 剩余时延变成**非用户可见** | 150–400 行、**两条调度路径**、需在途状态位；新失败模式"挂起/重试"；`releaseAndReinitRequest` 会清 `intParams`；CUDA 上下文与页租约 | **治本** | **改动面最大、风险最高**（出错是"请求卡死/页泄漏"这类难查问题） |
| 3 | **写侧命中阈值** | vLLM `store_threshold`；SGLang `write_through_selective`(hit≥2)；Dynamo `presence_lfu`(≥8) | **✅IN** §4.3 **C1** | 少写盘 ⇒ 削写尾巴、降 CPU/IO、延磁盘寿命 | 短请求不入盘 ⇒ **命中率下降** | **零代码**、秒级回退 | **零实测数据**（全仓无任何打开后的实测）⇒ 命中率代价未知 |
| 4 | **命中量门槛** | LMCache `min_retrieve_tokens`（命中太少就重算） | ⚠️ 仅标"候选"（§4.3 C2） | 省掉"只命中几百 token 却花 0.55 ms/token 读盘" | 命中率统计口径要改（LMCache 仍用命中数做 `skip_leading_tokens`）；阈值定错会白丢可用命中 | 业界成熟（有默认值与文档解释） | 需先测"重算 vs 读盘"的**交叉点** |
| 5 | **在途额度有界** | LMCache `--l2-prefetch-max-in-flight=8`；TRT 有界队列 | **✅IN** §4.1 **A4** | 防最坏情形（`3×(1+M)+C` 无上界；C 可达 ~143） | 加了上限 ⇒ 极端情况**少尝试**，可能放弃本可成功的父检查点 ⇒ 整段重导 | 与两家同构 | **上限值要选**：太小误伤、太大等于没加 |
| 6 | **读侧并发** | vLLM `n_read_threads=16` | ⚠️ 仅 Track D 标"最后做" | 1525 ms 完整性 SHA 可降到 ~0.2 s（本机 8 进程 SHA 3.0 GB/s） | **碰顺序/完整性契约**；单槽记录缓存跨线程更难用；**CPU 竞争更凶** | 与 vLLM 一致 | 与 **A1 收益部分重叠**；并发是我们的历史难点区 |
| 7 | **预取 / 计算-传输重叠** | SGLang `prefetch` 三策略 + **Compute-Transfer Overlap** | **★OUT**（不在方案） | 把传输时延**藏起来** | 我们恢复是**整段同步 H2D**（`SyncCurrentThreadStream`）⇒ 要改分层流水线；**依赖 B2 先落地** | 业界已验证（3× IO kernel + 重叠） | 改动落在**模型前向路径**，风险高 |
| 8 | **淘汰水位/比例** | LMCache `trigger_watermark=0.8` + `eviction_ratio=0.2`；vLLM `lru` | **★OUT**（不在方案） | 容量行为更可预期 | 我们现为 `quota + Compact + Erase`，改水位+比例**可能与用户 2026-10-01 裁定"保最新丢最旧"冲突** | 先核现状即可，成本低 | **可能与既有用户裁定冲突** ⇒ 谁优先须用户定 |
| 9 | **写前逐对象复算（关掉）** | 业界无此概念 | **★OUT**（仅提"单独立项"） | 省每检查点 **≈401 ms**（历史实测 `object_verify_ms`） | 坏写只能靠读回校验兜底（写后才发现） | 仓库早有此建议 | **碰完整性红线**，须字节级回归 + 单独批准 |
| 10 | **主机预算/准入** | Dynamo 明确警告"CPU 缓存 < GPU 缓存会 **churn**" | **★OUT**（不在方案） | 按官方规则校正预算，避免抖动 | 我们 `host_limit` **实测可达 25.7 GiB**（远超帮助串说的 8 GiB）；收紧会**限制容量、可能降命中率** | 有官方原文警告 | 盲目照抄可能压掉已有容量优势 ⇒ 先查"我们的 churn 存不存在" |
| 11 | **部分命中 / 前缀截断** | SGLang page 粒度命中；LMCache `skip_leading_tokens` | **★OUT**（不在方案） | 部分命中利用更充分、避免重复落盘 | 我们已有 `minCachedPages` 截断（§3.5/`ISSUES…` §26 P-d 认为已"不存在恢复了用不到"）⇒ 改反而引入风险 | 口径统一 | **先核等价性再决定**，不为对标而改 |
| 12 | **partial keep** | vLLM：短读后**成功的前 N 个保留**、之后 `mark_miss` | **★OUT**（不在方案） | 能救回"只坏一块"的场景（我们现在整次 `Load` 失败 ⇒ 全废） | "部分恢复"上浮 ⇒ 长度/身份校验、预算记账都要跟着改 | 有业界先例 | **语义变松、复杂度上升**（我们本是 fail-closed） |
| 13 | **写盘流水线异步 defer** | vLLM `worker.py`：落盘 defer 到下一步 | ⚠️ 仅附录提过 W-B1 | 缓解"写尾巴长"（我们落盘单价中位 **4.6 s**） | 我们已有 prep+actor+N worker，再改要动**写路径核心** | 与 vLLM 官方一致 | **与那 8 秒无关**，属另一问题域 ⇒ 优先级低于 A 组 |
| 14 | **容量规划口径** | 业界用 block/page 口径 | **★OUT**（不在方案） | 统一口径，避免外推错（我们出过"189 MB/检查点"重复计数事故） | 无实质负面 | **零代码**、纯口径 | 无 |
| 15 | **停机 / drain 收窄** | SGLang：**drain 仅用于 attach/detach/flush 等破坏性操作** | **★OUT**（不在方案） | 去掉一类**无界等待** | 收窄后可能读到"尚未发布"的数据（读路径只认 `roots live=1`，风险可控） | 能消掉一类卡死风险 | 要先确认"收到什么范围"安全 |

**统计**：**✅IN 5 项**（1、2、3、5 ＝ A5/B2/C1/A4；另 4、6 为半覆盖）｜**★OUT 10 项**（7–15 加 4、6、9、13 的完整形态）｜按用户令：**★OUT 的 10 项必须逐项获批后才能做**。

**建议（供审查时参考）**：先补 **15（drain 收窄，可并入 B2）**、**12（partial keep）**、**14（容量口径，零代码）**；**8、9 两项**因可能与既有用户裁定/红线冲突，应最后评估；**4、6、7、10、11** 需先做前置核查。
