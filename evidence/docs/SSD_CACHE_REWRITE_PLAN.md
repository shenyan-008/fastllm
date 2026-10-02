# FastLLM SSD 缓存写入核心重写：调研结论与执行规格

版本：2.1（2026-09-28，补齐 v3/v4 版本协商与 Python/native 接线版）
状态：方案已形成；重写尚未实施，不能据此宣布产品修复完成。  
范围：写入调度、提交索引及它们必需的恢复/兼容适配。保留模型状态语义和旧格式读取。  
授权：用户已批准本次方案更新和自审记录追加。本轮不实施重写、不编译、不启动服务、不删除/迁移缓存；Git 提交需以单独授权为准。
项目根：/mnt/nvme/LLM/0925；代码仓库：项目根/fastllm。本文中的仓库路径均相对于 fastllm，另有说明的除外。

> **【2026-10-02 现状校订说明（追加，不改动原文）】**
> 本文正文的版本、状态与若干实现假设，形成时间早于实际重写落地（本文最后一次提交为 2026-09-29：`188c7365`/`9119fb1a`/`33d69e94`；重写分支 `feat/ssd-write-core-v4` 的 Route B 与写路径并发化等提交均为 2026-10-02）。因此第 4 行“重写尚未实施”、§9/§10.1 的“固定扇出 64 不可变 manifest tree”、§11.3 的 `graph_nodes/edges/roots`、§21/§22 的完成度判断等，均需以本文件内逐节的 **【2026-10-02 校订标注】** 为准；原文保留不删，作为当时的方案与证据边界记录。
> 批准来源：`evidence/machine-accept-20261001/PLAN-v3.md:53`（E1 文档同步范围：§9/§10.1/§21/§22/§23/§1.1）。本次校订只追加标注、不重写段落、不改产品代码。

## 0. 接手者先读：决策和不可越过的边界

**选择有边界的核心重写，不整套推倒，也不继续沿当前大 Export 临时叠补丁。**

这是工程方案选择，不是证明“SQLite 无法满足需求”或“原读系统不能修”。已证实的瓶颈能在写入与提交边界内处理；全面替换模型捕获、命中判定和恢复数学语义会扩大风险。

重写必须同时达到：

1. 目标负载中，检查点产生速度不持续超过后台处理速度。
2. Capture 不等待后台哈希、数据库、fsync 或队列排空；不能用阻塞请求换取 0 skipped。
3. 在 interval=2048、jobs=8、host_limit=2048 MiB 的 16K/32K 验收负载内，所有应产生的唯一检查点均可持久化。
4. 不因优化降低数据损坏、撕裂写入、旧格式兼容的校验能力。
5. 预算和队列计数覆盖真实保留的数据；不靠无限缓存、扩大 GPU pin 预算、减少检查点或改变模型参数掩盖问题。

必须保留：

- 普通 KV、linear attention、DFlash/MTP 的字节布局、长度/coverage 校验及恢复规则；
- 多模态 span、位置编码、prefix key、identity/family/provenance；
- FP16/FP8 已有合法转换及转换来源检查；
- 原先独立审计和三场景重启命中的要求；
- 旧格式读取算法和旧目录数据。允许增加只读适配，不能直接调用会修改旧目录的旧构造函数。

**生产实施前有两项决策门：D1-overload（第 7 节的极端过载策略）、D2-legacy（第 12 节的旧根目录挂载范围）。§6.1 的 D2-stream 是 KV 循环流水线，三者不是同一件事。版本协商合同见 §13.1，未按该合同完成接线不得进入 P2/P3。未拍板的策略不得由执行 AI 自选。** 其余内部实现选择在本文明确给出。

本文件不承诺无限负载下同时“固定内存、请求零等待、缓存零损失”；这三项在持续生产速度大于消费速度时不可兼得。

## 1. 冻结的真实状态与版本边界

### 1.1 产品代码与产物

研究时产品源码最后一次提交：

- 73605a5d2c1737d39c6efd4ad82161e35e63c351：紧凑序列化，并包含批量临时 refs 表改动。
- f403a32cc48c4319ef96ec84fb2e9dc44fb5892c：packed-log-2 清单摘要。
- b7972e298b0efb7ace5284232f6055c220b5aa3e：双 worker、批量对象哈希、去重、Capture 等待等改动。
- a9020bef95f48d4acaabe08951d688e98afcbc87：S1，作为已有完整性证据的比较基线。
- master 固定为 9cc7d06953dbe8ba9a2438e3cceb3c5897253d47，禁止切换、合并或修改。
- 旧回退标签 ssd-prebaseline-20260927 对应 7f222376；实施前用 git rev-parse 核对，不猜完整哈希。

> **【2026-10-02 校订标注 1｜§1.1 标签哈希更正】**
> 已按本文要求用只读 git 命令复核，**实测与原文不符**，应更正为：
> - `git rev-parse ssd-prebaseline-20260927` → `2caf0a9762c422e73a18d3f635f858ce389e41e6`（短哈希 `2caf0a97`）；`git show-ref` 亦为 `refs/tags/ssd-prebaseline-20260927 → 2caf0a97…`（与本工作树同一个 `.git`）。
> - 原文 `7f222376` **未找到**对应对象（不确认它指向何物，不猜测）。上列其余提交哈希（73605a5d / f403a32c / b7972e29 / a9020bef / master 9cc7d069）经 `git cat-file -t` 复核均存在。
> 依据：只读命令输出（2026-10-02，工作树 `fastllm-ssd-rewrite`，HEAD `b8df7096`）。

文档提交会继续移动 feat/ssd-prefix-cache 的 HEAD，不改变以上产品版本。后续冻结测试同时记录产品源码指纹和库指纹，不能把“文档提交导致 HEAD 变化”误当产品变化。

实际使用的库是 build-ssd/tools/ftllm/libfastllm_tools.so：

| 版本 | SHA256 | 已有证据范围 |
|---|---|---|
| S1 | 5fd693180efd21429960429eb52188480f7f8924cc28d39fc6e5f8e245992832 | baseline-s1c 等 |
| b797 候选 | 7a2ee38ac496984b56bfbbfa2e506796801ce8188d4cdd3bcc9395a20109be29 | final-accept 原矩阵 |
| D3/f403 | 93a9920709a4afbec28bdcb07841284c220b21a7767da987c07d990f426a1e1a | d3-final、新格式并发 |
| 73605 当前库 | e698ac281527e219c56edf5283d0bffbc2d5b855543f6496a564db7406ca727b | 编译完成；新增存储回归失败，不能继承前版性能/完整性结论 |

已有未提交文件：test/basic/test_disk_prefix_cache.cpp。研究时文件 SHA256：
afc8f653b2e14f7f4c6cf1e6dc42b4bea36499703e1cebf1607986485823c4c9。
里面有有价值的损坏恢复、并行 chunk 测试，不能覆盖、删除或随文档一起提交。

项目根 DATA_PROTECTION.md、LIMITS.md 缺失，用户已明确确认“从未建立”。不再反复询问，不自行创建；口头保护约束照常有效。

### 1.2 当前失败，不得写成通过

- 最新 storage test 报 database table is locked code=6。
- 失败夹具：build-ssd/ssd-throughput-20260928/tmp/fastllm-ssd-v3-test-Q8kkBn。
- Capture 仍有等待后台容量和重复 owner 完成的条件变量。
- D3 的新格式 full rebuild 默认校验仍有缺口，见第 3 节。
- 没有当前最新产品库的完整新矩阵结论。
- 没有重写版实测，没有 250K 最终验收。
- 原 AGENT_HANDOFF.md 和 EXPERIENCE.md 部分“最终通过”描述已过时；以本文件的版本/范围限定为准。

## 2. 调研方法、数据与不能混用的口径

调研范围：当前关键调用链、S1/b797/D3 日志和 manifest、恢复单测、构建/实际加载路径、本地固定版本 vLLM/FlexKV/LMCache 源码、SQLite 内存最小复现，以及固定提交的 vLLM/SGLang/Mooncake/CacheLib/RocksDB/TensorStore/TensorRT-LLM 官方源码与设计文档。没有对外部项目做本机吞吐竞跑，没有宣称读过这些项目所有代码；只把 §4 列出的具体路径作为证据。

### 2.1 原始 S1 成本分解怎么理解

用户原始 12 样本中位为 1905 ms，179.75 MiB 有效状态。
StoreBytes 的 hash_ms 是逐对象摘要计时；Append 只有摘要字节/次数计数，缺少独立摘要计时。因此：

- StoreBytes 约 601 ms 有插桩支持。
- Append 约 601 ms 是按相近字节数与摘要速率推算，不是第二条独立 601 ms 计时。
- 两项各约 32% 可用作量级判断，不能作为精确相等结论。
- flush 的“非摘要”是扣除推算值的残差；会包含分配、拷贝、事务、锁、fdatasync、目录扫描/配额等。
- linear_ms/spec_ms 各自包含 StoreBytes/Flush，不能与 store-profile 再直接相加。
- 全部检查点的中位数不等于若干子项中位数之和。
- 新版本并行哈希没有全部计入旧 hash_ms，全局 StoreProfiler 又会被多个 worker 重置，不能据 hash_ms=2 ms 声称对象摘要几乎免费。

新实现必须补齐第 14 节计时后，才可再次做互斥成本分解。

### 2.2 同口径文本三轮结果

位置：build-ssd/ssd-throughput-20260928/{baseline-s1c,final-accept,d3-final}/round-*/server.log。
每组 16K/32K 各三轮，共 66 个检查点；表格数值由日志实际重新计算。

| 产品版本 | 全部 total 中位 ms | 超过 1720 ms | 累计位置 2048 的中位 ms | 累计位置 30720 的中位 ms |
|---|---:|---:|---:|---:|
| S1/baseline-s1c | 2211.7 | 66/66 | 1962.25 | 2835.2 |
| b797/final-accept | 1818.55 | 48/66 | 1568.0 | 2404.7 |
| D3/d3-final | 1225.5 | 5/66 | 987.65 | 1796.3 |

这些组的库不同；73605 尚不能借用 D3 数值作为自身结论。

**重要纠错：上述全部 interval=2048。日志 tokens=4096 是累计位置，不是一次 4096-token 增量。此前“4096 约 1033 ms 已达到 4096 门槛”的结论撤销。** 真正 4096 间隔必须单独配置、单独统计增量。

179.75 MiB = 188,481,536 bytes。吞吐按实际有效唯一字节计算，decimal MB/s 与 MiB/s 分开标注；不能用哈希累计字节或重复数据量夸大吞吐。

### 2.3 已确认的软件瓶颈

- 依据既有实测，SSD O_DIRECT 约 2.5 GB/s，写阶段设备利用率低；worker CPU 高、I/O wait 近零。当前问题不支持归因于 U.2 硬件带宽。
- 两遍大体积 SHA256、累计 KV 元数据处理、重复导出和准入策略共同影响检查点。
- 三路不同前缀旧候选：31 次入队/提交，14 次 checkpoint_queue_limit。
- b797 三路不同前缀：45/45，但有 14 次 backpressure 日志；零丢点不能证明无请求等待。
- D3 三路不同前缀：45/45，backpressure=0；响应总墙钟 61.248 s，含排空 63.766 s。这是一轮目标负载证据，不是任意负载保证。
- 相同 key 曾出现 975 chunks、1075.73 MiB 对象读回统计、约 56 s 才输出 already_present。需要在重工作之前合并。
- GPU pin 预算从 min(256 MiB,total/10) 改成 max(...) 只是扩大页面保留上限，不能计入吞吐收益；约 800K 是共享 KV 容量，单会话日志为 262144 token。

### 2.4 元数据和 SQLite 的真实证据

既有 CPU 微测以真实 32K state JSON 为输入，三次：

- pretty dump：约 362–389 ms；
- compact dump：约 87–94 ms；
- parse 加语义相等检查：约 120–143 ms；
- collect refs：约 18.5–18.8 ms；
- SQLite 内存库中 975 个 refs 的 prepare/find/insert：约 4.2 ms。

微测源码及 state：build-ssd/ssd-throughput-20260928/rootfix-20260928/metadata_bench.cpp、state32k.json。
这些数值不能直接等同于 live Commit 的分段耗时，但已否定“1 秒 commit 全是 SQL prepare”的先验判断。重写要去掉累计元数据重做及读回解析，不能只改 SQL。

SQLite 只在内存的最小复现：

~~~python
import sqlite3
db = sqlite3.connect(":memory:")
db.executescript("CREATE TABLE events(x); INSERT INTO events VALUES(1),(2);"
                 "CREATE TEMP TABLE commit_refs(x);")
cursor = db.execute("SELECT x FROM events")
cursor.fetchone()  # cursor 仍未走到 DONE
db.execute("DROP TABLE commit_refs")  # database table is locked, code=6
# cursor.close() 后再 DROP 可以成功
~~~

code=6 是 SQLITE_LOCKED，不是 SQLITE_BUSY(code=5)。当前 Scan 的活动 events cursor 与 ApplyEvent 的 DROP TEMP TABLE 具有相同冲突条件；这不是 SSD 慢导致的，也不能靠增大 busy_timeout 解决。精确持锁语句仍应在原生回归中定位后验证。

## 3. 代码复核发现的正确性风险

以下是静态代码依据；除专门说明外，不冒充已重现的运行故障。

| 位置（73605 产品源码行号） | 问题 | 重写必须满足 |
|---|---|---|
| qwen3_5.cpp:10342–10370 | 持有全局 snapshot mutex 时调用 Capture；Capture 可以等待 | 发布 snapshot 后取强引用、释放全局锁再登记持久化 |
| qwen3_5_persistent.inc:800–818 | Capture 内 BeginRead/Load/布局 dump | 继承检查与索引访问移入后台或预先准备的只读视图 |
| 同文件:864–876 | 队列与去重等待发生在请求路径 | Capture 无等待后台的 condvar/future/join |
| 同文件:38–47、996；disk_prefix_cache.cpp:1224 | WriteSession 保存 shared_lock，共享状态在 worker 间流动 | 线程所有权明确，禁止在另一线程解锁原线程持有的 std::shared_mutex |
| 同文件:102、1136 | dedup 保存完整累计 Json，完成条目未见稳定有界淘汰 | 有界 in-flight 表、只保留完成句柄，GC 保护与退出释放完整 |
| 同文件:874–889 | wait 解锁后继续使用可能已被失败线程 erase 的 map iterator | 不跨等待保留 iterator，使用稳定 ticket ID/强引用 |
| disk_prefix_cache.cpp:1429 左右 | std::move(payload) 与 future.get 在同一调用实参中 | 先 get 完成，再移动 payload；不依赖编译器实参求值顺序 |
| 同文件:63 | 全局 StoreProfiler 被并行任务 reset | ticket 独立计数，最终聚合；CPU 累计与墙钟分开 |
| 同文件:923、IndexPacked 的 StrictVerifyEnabled 分支 | D3 rebuild 仅验表摘要，非 strict 不重算 payload hash | 恢复/重建必须逐对象验 SHA256，不受线上 strict 开关控制 |
| 同文件:IndexPacked | strict hash 在完整边界检查前执行 | 先格式、长度、溢出、覆盖检查，再访问 payload/hash |
| ApplyEvent/Scan replay | 活动 cursor 内 CREATE/DROP TEMP 表 | 初始化时建 schema；事务 DML 复用 prepared statements；重放先关 cursor |
| 旧 Impl 构造函数 | 即使想“读旧缓存”，仍会 PrivateDirectory/Recover/清 reservation/写 meta | 专门 LegacyReadOnly 打开方式，禁止借用有写副作用的构造路径 |

特别注意：对象清单摘要绑定“应当有哪些对象”，本身不证明那些对象完整写到盘上。读取对象时验 hash 能拒绝坏数据，但不能替代重建时的拒绝发布。D3 正常写/读通过，不代表撕裂恢复已通过。

## 4. 外部项目参考及适用限制

本次自审固定了源码版本；版本号是研究证据边界，不表示这些项目的最新主干，也不把它们的吞吐数字移植成 FastLLM 结果：

| 项目 | 固定提交 | 精读证据 | 采用到 FastLLM 的原则 | 明确不能照搬 |
|---|---|---|---|---|
| vLLM | `ddd6fbca148a867aad1fcab7ec72f582b9977db4` | `vllm/v1/kv_offload/tiering/fs/io.py:99–140`；`thread_pool.py:25–151`；Mooncake `scheduler.py:450–643` | 临时文件只在完成后替换；读写队列独立；精确 pin 的 block 只有所有 rank 完成才释放；boundary/SSM 状态单独保活 | `os.replace` 不是 fsync；vLLM 的请求/块粒度不等于 FastLLM 的中间 2048 checkpoint |
| SGLang HiCache | `090439bf8f9a73ba999faac2a1179c6714adac58` | `docs/docs/advanced_features/hicache_design.mdx:67–153`；`python/sglang/srt/mem_cache/hicache_storage.py:170–343,475–556,624–719`；`storage/file/lru_file_evictor.py:12–18,165–240` | 分层命中、页面批量/传输重叠；写入先 reserve，成功 commit，失败 abort；额外状态池取最小可用前缀；写回策略显式区分 | file backend 是 raw bytes key/value，没有 FastLLM 的记录提交或断电证明；`write_through` 不等于 durable |
| Mooncake Store | `f8b50d5f1a2fa4d33d029ed1e82188de70b137f0` | `docs/source/design/store/ssd-offload.md:61–93,136–151,169–240,244–295`；`mooncake-store/include/file_storage.h:23–45` | 后台心跳驱动 offload；驱逐分 Prepare/通知/Finalize 两阶段；读中 inflight guard；O_DIRECT/io_uring 只解决 I/O 组织；重启 ScanMeta 重注册 | 文档明确本地删除/通知窗口仍需跨节点协调；OffsetAllocator 后端重启不恢复旧对象；不把 SSD offload 当断电数据库 |
| CacheLib Navy | `af7d15b07e2e5131c8c1da026e792b21639afcae` | `website/docs/Cache_Library_Architecture_Guide/Navy_Overview.md:7–18,26–84`；`allocator/nvmcache/InFlightPuts.h:35–175` | 明确 admission、最大并发/内存准入、同 key 单飞和可重试状态；用 owner token 控制生命周期 | Navy 文档明确为缓存牺牲 durability，不能作为本方案的持久性证明 |
| RocksDB | `4052fccde9d9533fa9c57749b63ba3cda2c9b134` | `docs/components/write_flow/03_wal.md:5–10,55–95,109–137` | WAL 先于内存状态；固定块/CRC/片段顺序；恢复识别截断和缺失；把 fsync 模式写进语义 | 不引入 RocksDB；其 WAL/LSM 成本和 FastLLM 对象格式不同 |
| TensorStore OCDBT | `12be18d1395a59387ddf855a9f4a5b00d8dc8b7f` | `kvstore/ocdbt/format/manifest.h:22–76,118–147`；`non_distributed/read_version.cc:45–60`；`non_distributed/btree_writer_commit_operation.cc:286–320` | 不可变 version tree + manifest 根；读者按代数读取；更新节点后再写新 manifest；保留有限历史版本用于恢复 | 不能直接复用其 B+tree 编码或对象 API；本方案的 KV bundle、linear/spec/media 语义不同 |
| TensorRT-LLM KV manager | `0c58480ca680f2946bb94315af3517c9c7000bca` | `cpp/.../storage/core.cpp:41–63,89–118,254–260`；`lifeCycleRegistry.cpp:30–64` | slot 复用前等待 CUDA event；把 attention 与 SSM 生命周期区分；资源析构检查未完成 event/occupied slot | 该组件是设备内页管理，不是 SSD 记录/恢复实现 |

保留的本地参考仍包括 FlexKV `738ddc141a198b4e20de6c5d1f0128e387f7fdb2`、LMCache FS `1a4b40b1d79b0e76244f127f96ee0982f8bd270f`：前者用于短 I/O/EINTR/gather，后者用于临时结果和可见对象分离；LMCache FS 的 `write/close/rename` 路径未证明 fsync，原子 rename 不能单独代表断电持久。

固定版本的官方入口（接手 AI 可直接打开对应 commit）：

- [vLLM](https://github.com/vllm-project/vllm/tree/ddd6fbca148a867aad1fcab7ec72f582b9977db4)、[SGLang](https://github.com/sgl-project/sglang/tree/090439bf8f9a73ba999faac2a1179c6714adac58)、[Mooncake](https://github.com/kvcache-ai/Mooncake/tree/f8b50d5f1a2fa4d33d029ed1e82188de70b137f0)。
- [CacheLib](https://github.com/facebook/CacheLib/tree/af7d15b07e2e5131c8c1da026e792b21639afcae)、[RocksDB](https://github.com/facebook/rocksdb/tree/4052fccde9d9533fa9c57749b63ba3cda2c9b134)、[TensorStore](https://github.com/google/tensorstore/tree/12be18d1395a59387ddf855a9f4a5b00d8dc8b7f)、[TensorRT-LLM](https://github.com/NVIDIA/TensorRT-LLM/tree/0c58480ca680f2946bb94315af3517c9c7000bca)。

这批参考共同支持三个边界：**数据拥有权必须覆盖异步 DMA/哈希/提交全生命周期；容量不足必须有显式准入结果；可见发布必须与物理写完、恢复记录和索引投影分开。** 它们没有提供“U.2 带宽高所以软件不会丢点”的证据，反而都把队列、owner、准入、重试、eviction 或恢复单独处理。本方案不直接替换成 LMCache/FlexKV/Mooncake，因为 FastLLM 还必须保持 linear recurrent state、DFlash、媒体 span、模型 identity 和 v3 旧读语义；也不引入 Redis、远端服务或新的运行依赖。

### 4.1 深度调研后的方案修正

1. **异步完成不等于 durable。** vLLM FS 的 `os.replace` 只建立文件名可见性；Mooncake 的 `NotifyOffloadSuccess` 是 master 元数据发布；SGLang `set()` 的 `commit` 是本地 reservation 完成。FastLLM 只有在数据容器、控制日志及需要持久化的索引均完成同步后才可产生 `DURABLE`，并在日志中记录同步模式。
2. **pin 的终点必须是实际读者不再使用。** vLLM Mooncake 为每个 store job 引用准确 block，所有 rank 完成后才释放；TensorRT-LLM 在 CUDA event ready 前不复用 slot。FastLLM 的 GPU page lease 到 D2H event 完成才释放，host buffer 到哈希和提交引用消失才回收；linear/spec/SSM 不可套用普通 KV 的“增量可推导”假设。
3. **单 actor 只能串行控制面。** 数据 D2H、对象 SHA256 和已验证对象写入保持并行；CommitActor 只串行同一 canonical root 的发布与 SQLite DML。必须记录 actor queue/critical wall；若控制面达到瓶颈，先按 root 分片并保持每 root 单写者，不能无证据增加 writer 破坏顺序。
4. **journal 与 SQLite 不能互相冒充。** v4 控制日志是恢复发布顺序的权威；SQLite 是可重建的查询投影。SQL WAL/FULL 只能证明索引页的同步，不能证明大对象已写好；对象/控制日志同步失败时不得 ack。这样避免把 payload 再复制进 SQL，也让 `RebuildIndex` 有确定来源。
5. **容量策略必须是产品契约。** CacheLib Navy 的拒绝、SGLang 的 best-effort/wait/timeout、vLLM 的 DropStorePolicy 都承认有限预算下的取舍。FastLLM 目标负载继续要求 0 skipped；无限过载下仍必须在 D1 门选择“漏点并显式报告”或“延迟准入保证完整”，执行 AI不能自行替换。
6. **本次发现的版本接线缺口已升级为实施硬门。** Python 当前 `FORMAT_VERSION=3`、旧 C ABI 单值返回 3、`Ensure` 的 manifest/env 检查和 `DiskPrefixCache` 的 `/v3` 有副作用构造不能直接承载 v4。必须按 §13.1 采用“旧单值 ABI 保留 + 新 capability/config ABI + v4 新根 + LegacyV3Reader”的组合；只把常量改成 4、只把返回值改成集合、或让 v4 writer 先构造再校验，都判为候选失败。

## 5. 推荐边界与实现基线

### 5.1 保留/重写/修正

保留模型的 SaveLinear/LoadLinear、SaveSpeculative/LoadSpeculative、Import 的布局/coverage 校验、prefix identity 算法和现有 C/Python 外部使用方式。

重写：
- 当前 queue/ExportState 大锁调度；
- 写 Session 的对象准备、持久化提交、同 key 完成协议；
- 累计 KV manifest 写入方式和增量引用索引；
- 新格式恢复/GC 与发布协议。

修正旧格式适配：
- 保留 v3 的字节读取和校验语义；
- 加只读 facade，禁止在打开旧目录时修改 catalog、pins、metadata 或格式；
- packed-log-2 的严格/恢复对象校验补齐，但不要修改旧容器字节。

> **【2026-10-02 校订标注 2｜§5.1 末条“packed-log-2”不适用本基线】**
> `packed-log-2` **只存在于另一分支的提交 `f403a32c`**（分支 `feat/ssd-prefix-cache`，`src/utils/disk_prefix_cache.cpp:86` 的 `FormatText = "fastllm-prefix-v3 packed-log-2\n"`；同文件 `:988` 的 `SetMeta(rebuilt,"format", manifestRecordHash?"packed-log-2":"packed-log-1")`）；它**不属于**被验收的 `feat/ssd-write-core-v4` 基线。本基线（HEAD `b8df7096`）内 `grep -rn "packed-log-2" src include` **0 命中**，v3 侧只有 `packed-log-1`（`src/utils/disk_prefix_cache.cpp:96`、`:1211`）。
> ⇒ 本条的适用范围应限定为：**针对 `f403a32c` 产物**；“对本基线不适用”，除非先引入该格式。这属“计划与基线不符”，已与 `PLAN-v3.md:78` 的同类判定（“本基线 grep 为 0 命中 ⇒ 计划与代码基线不符”）一致。
> 依据：`git grep -n "packed-log-2" f403a32c… -- src include`；本工作树 `grep`。

### 5.2 隔离实施

推荐未来实施从 S1 a9020bef95f48d4acaabe08951d688e98afcbc87 创建项目内独立 worktree/分支，而不是在存在未通过回归的 73605 上继续堆改。这是隔离，不是回退当前分支。

实施授权后再执行（本次只写方案，未执行）：

~~~bash
git -C /mnt/nvme/LLM/0925/fastllm worktree add \
  -b feat/ssd-write-core-v4 \
  /mnt/nvme/LLM/0925/fastllm-ssd-rewrite \
  a9020bef95f48d4acaabe08951d688e98afcbc87
~~~

若目标路径/分支已存在，先核对用途；不覆盖、不 reset。
当前未提交测试先独立备份，按差异移入新 worktree；b797/f403/73605 仅作为参考，不能整段无审查复制已知问题。
复用紧凑序列化、哈希并行、drain 接线时分别给回归，不改变模型数学。

## 6. 目标组件和接口合同

组件是职责边界，不要求每个概念创建独立大类。

| 组件 | 所在线程/所有权 | 输入/输出 | 禁止事项 |
|---|---|---|---|
| Model adapter | 请求/推理线程，短临界区 | immutable snapshot → TryAdmit | SQLite、文件锁、后台完成等待、fsync |
| CaptureCoordinator | 后台；每 root 一实例 | ticket → 可安全读的 host chunks | 使用失效 ResponseContext 指针 |
| HashPackPool | 固定线程池，初始 4 worker | immutable chunk → HashedChunk | 修改 catalog、每 bundle 临时起线程 |
| CommitActor | 每 canonical root/进程一个 | PreparedCheckpoint → CommitResult | worker 并行写 DB、持有模型锁做 I/O |
| V4 reader | 只读、session lease | root → 规范化 checkpoint/chunks | 暴露未验证数据给已发布模型状态 |
| LegacyV3Reader | 只读适配 | v3 state → 相同规范化接口 | Recover/PutMetadata/清 pins/修改旧文件 |
| Recovery/GC | 独占维护阶段或 actor 控制 | journal → catalog/回收任务 | 破坏活动 reader 或在途 ticket 的对象 |

目标/encoder 两个 cache namespace 共用同一 root 的 CommitActor；不能每个 namespace 各自创建“唯一 writer”。

建议公共内部类型：

~~~cpp
struct TicketId { uint64_t request_id, sequence; };
struct ChunkRef { Digest256 hash; uint64_t bytes; ObjectKind kind; };
struct HashedChunk { UniqueBuffer bytes; Digest256 hash; HashTiming timing; };
struct PreparedCheckpoint {
    TicketId ticket;
    CheckpointIdentity identity; // prefix/family/dtype/provenance/layout ABI
    ManifestRoot root;
    std::vector<HashedChunk> new_objects;
    ResourceReservation credits;
};
enum class Admission { Accepted, Joined, AlreadyDurable, CapacityUnavailable, Stopping };
enum class Terminal { Committed, Failed, Cancelled };
Admission TryAdmit(SnapshotDescriptor snapshot, TicketHandle& out); // 不等待后台
CommitFuture Submit(PreparedCheckpoint&&); // 只入后台队列
DrainResult Drain(Deadline deadline);      // 仅 shutdown/管理接口可等待
~~~

不能把任意用户传入的 hash 直接当“已验证对象”。HashedChunk 由内部工厂构造，hash 对应拥有且不可变的 payload；先等 hash future 完成，再移动/归还 buffer。normal、strict、recovery 的校验路径统一使用同一布局解析器。

### 6.1 D2-stream 的实际流水线（必须按序消费）

每个 checkpoint 使用固定数量 `K` 的 host/pinned slot（初始建议 `K=4`，不是每个 rank 各分配一组）：

1. Capture 只登记 `TicketId`、不可变布局描述和 producer CUDA event；后台 copy stage 按 event 完成顺序取得 slot，执行 D2H。event 未完成时既不能读 GPU page，也不能释放 page lease。
2. slot 进入 `HOST_READY` 后转移给 HashPackPool。每个任务有独立 EVP/SHA256 context；哈希线程不能读模型状态、不能写 catalog，也不能复用仍在异步读取的 slot。
3. 哈希完成后，按同一 ticket 的 `sequence` 放入有界完成队列。CommitActor 只接受序列上已经具备的 `HashedChunk`，可把多个已 ready 的小 checkpoint 合并为一次控制面提交，但不能越过缺失的前序 checkpoint。
4. CommitActor 写对象/manifest、执行同步和索引事务后发布 `DURABLE`/`INDEXED`，再释放对象 buffer 和对应 host credit。若对象已存在且 hash/length/type 一致，只释放新 payload，不伪造新的对象写入。
5. `K`、哈希线程数、完成队列和 record staging 都由同一个 HostLimit 账本预约；任一环节满时 `TryAdmit` 返回明确的 `CapacityUnavailable`，不能在请求线程等待，也不能无限增长队列。

D2-stream 可能减少的是 D2H、对象哈希与下一份 checkpoint 的准备之间的空闲时间；它不会改变 SHA256 的总计算量，也不会自动解决 CommitActor/同步阶段的瓶颈。验证必须同时报告 hash CPU sum、hash critical wall、copy wall、actor queue、host peak 和逐 ticket 终态。

> **【2026-10-02 校订标注 3｜§6.1 当前实现现状】**
> `D2Stream` 已实现，且随 R1 写路径并发化改为**每个写 lane 一份**（不是全局一个）：`src/models/qwen3_5_persistent.inc:199-214`（每 lane 独立 `d2Stream`、独立 pinned 槽池与 pinned 内存）、`:771` 处 `CreateD2Stream`。但本节并列的“**跨检查点**三段重叠（第 N+1 个检查点的 D2H 在第 N 个哈希/写盘时已开始）”属于 §23 第 2 步，**尚未实现**，见文末 §23 校订标注与“2026-10-02 现状补注”。依据：源码（只读）。

## 7. 调度、背压与所有权（实施前决策门 D1-overload）

### 7.1 请求侧流程

1. 原生快照发布时取得 shared_ptr；释放 Qwen35LinearPrefixSnapshotsMutex 后再调用持久化 TryAdmit。
2. TryAdmit 仅进行身份描述、去重表查询和预算预约，不等待 I/O/队列。Ensure 的目录打开、恢复和线程初始化移到启动期。
3. 不持有 ResponseContext 裸指针进入异步任务。复制必要 token/media/position/identity 描述；不把 raw tokens 写进磁盘 manifest。
4. 预算预约成功才增加 page lease；记录实际 producer TP stream 的 CUDA event，不能拿无关线程默认流代替。
5. 捕获退出后，请求可继续推理；D2H 线程等待该 event。HostReady 前 GPU 页面不可重用。
6. D2H 完成且主机数据拥有权确定后释放 page lease；不等哈希/SQLite/fsync 才释放。
7. hash/提交失败也要按状态释放所有信用和资源；不能遗留 pin 或重复 ReleasePageIndices。

“Capture 不等待”指不等待后台工作；不意味着 CPU 登记和短 mutex 操作绝对耗时为零。需要真实计时和静态调用链证明，不只靠一个零计数器。

### 7.2 队列和 FIFO

状态：
ADMITTED → COPYING → HOST_READY → HASHING → PREPARED → DURABLE → INDEXED → COMMITTED。
终态：FAILED/CANCELLED；DURABLE 之后索引失败必须进入 RECOVERING，不能当未写过重新盲目追加。

- 状态由稳定 ticket 管理，不跨 wait 保存容器 iterator。
- 同请求增加 sequence，只发布已具备依赖的 checkpoint；不同请求可并行准备。
- 一个请求较早任务尚未 ready 时，不从同请求队列跳过它执行依赖它的后续任务。
- 禁止把 std::shared_lock/std::unique_lock 跨线程交接。IO lease 生命周期由对应 actor/session 明确持有。
- async failure 通过 completion 传递，不用整个请求的一把 mutex 包住全 Export。
- accepted tickets 在客户端取消后仍可完成持久化；除非数据尚未捕获或故障导致不可完成，必须报告明确终态。

### 7.3 内存预算，不能再扩大显存掩盖拥堵

建议初始配置（需在实施批准时确认，非本轮改默认）：

- hash pool：全局 4 worker，不是每次 std::async 起 4 个新线程；
- pinned copy slot：全局 4 × 8 MiB，分配给有就绪事件的 rank，不是每张 GPU 分别 4 个；
- hash staging：全局最多 4 × 8 MiB；
- record staging：最多 2 × 16 MiB；保持 PendingBytes 量级，避免 S2 的 96 MiB 分配死路；
- 元数据工作窗口：先预留 16 MiB，可用剩余总信用扩展；
- 以上基础窗口共 112 MiB，另外所有 retained snapshot、packing scratch、manifest node、去重 waiter、提交队列和复制缓冲均计账。

HostLimit 是持久化总保留预算，不只统计 job.snapshot。共享内存按 allocation ID 防重复收费；即使只保存 shared_ptr，也要统计被持久化额外延长寿命的数据。
禁止所有信用都被快照占满而让前序任务无法取得完成所需 buffer：入队前预留 completion workspace，并设独立最小执行窗口。

GPU：
- 推荐恢复 S1 保守 cap=min(256 MiB,total_pool/10)，优先靠及时 D2H 释放，而非保留 max(...) 扩容。
- 任何提高 cap 必须单独解释实际 pin 峰值与推理容量影响，不能把 budget 倍数称为吞吐提升。
- 保持 KV pool sizing、max_context_length、chunked_prefill_size、max_batch 不变。
- 800K+ 是共享 KV 总容量；单请求上下文仍按模型/API 限制验收。

### 7.4 必须拍板的过载策略

无论旧实现还是重写，若持续生产率 λ 大于消费率 μ，则队列按 (λ−μ)t 增长；有限内存最终用完。指针排队、无限重试、完成通知不能改变这个事实。

**硬目标不变：规定验收负载内零漏点、零后台容量等待。**

仅对超出能力的极端情况，用户在实施前选择：

A. 优先推理延迟：TryAdmit 失败立即显式记录 persistence_admission_failed/degraded，准确报告漏掉的 checkpoint；绝不伪装成 durable。此模式仍会漏点，未经批准不能作为默认。
B. 优先持久化完整：由调度器延迟后续新请求准入，必要时暂停该请求到下一个安全边界；不在全局模型锁里等 SQLite。此模式会增加等待/TTFT，未经批准不能作为默认。
C. 外加资源层：批准专用 host/durable spill 与配额、额外 IO 和恢复协议；仍然有最终容量上限，不是免费“永不丢”。

本方案建议目标负载通过后再选 A/B 的明确产品契约；没有选择时可以实现并测试 CapacityUnavailable 接口，但不能宣布生产版完成，也不能偷偷加降级行为。

## 8. 去重与失败协议

去重键至少包含 identity、prefix、provenance、layout/encoding 语义。不能只拿 token length、request pointer 或未经验证的字符串存在性判定复用。

1. 进程内目录快照命中 durable key 时，取得 reader/graph lease，再复用规范化描述；不在 Capture 打开 SQLite。
2. in-flight 同 key 加 waiter；等待只发生在后台 completion graph，不在模型线程。
3. waiter 只保留完成与继承所需的描述；如果要允许失败后接管，必须保留独立预算内的合法快照，不能释放数据后宣称可重试。
4. 若 owner 失败且 waiter 无数据，则该 waiter 明确 FAILED；不得伪造成功或无限重试。
5. 已 durable key 的最终发布仍做语义等价检查；不同语义冲突报 checkpoint_key_conflict。
6. inFlight 在终态全部确认后删除；完成 cache 有界、绑定 catalog generation/lease，不保留无限完整 state JSON。
7. 跨进程并发最终 key 冲突由提交 lease 和唯一约束处理；不保证跨进程在 D2H 前去重，但必须幂等、不可覆盖不等价内容。
8. 模型 RAM prefix hit 可能令 live 同 key 测试根本不走持久化去重。报告 RAM hit 与 dedup_joined 分开；用可控 CPU/mock 测试覆盖 owner 失败、取消和重试竞争。

## 9. 增量清单：消除累计重做，而不是换一种巨大 JSON

> **【2026-10-02 校订标注 4｜§9 与 §10.1 的 tree 假设已被 Route B 块链取代】**
> 本节“固定扇出 64 的不可变 KV manifest tree”在生产布局中**已被取代**：实际采用的是 **Route B 块链**——每个 **256-token 内容寻址块一条独立对象** + **父哈希链**（`BlockKey_i = H(BlockKey_{i-1}, 块内容摘要, 块内 token 数)`，域串 `fastllm-block-chain-v1`），检查点 state 从 O(上下文) 降为 **O(1)**（只存链尾键 + 块数）。
> 代码依据：`include/utils/disk_prefix_format_v4.h:41-58`（`kObjectBlock=5`、`kDefaultBlockTokens=256`、`kMaxBlockCount`、`kBlockChainDomain`）；`src/utils/disk_prefix_cache.cpp` 的 `SplitBlocks`（`:495`）、`BuildBlockChain`（`:554`）、`ParseBlockRow`（`:592`）、`ChainBlocks`（`:4212`）。
> **FORMAT 文本不变**：磁盘上的 `FORMAT` 仍是 `fastllm-prefix-v4 manifest-tree-1`（用户 2026-10-02 拍板，不改字符串、只作文档标注）；`include/utils/disk_prefix_format_v4.h:23` 与 `PLAN-v3.md:38`。该字符串是历史命名残留，不代表当前 KV 布局仍是 manifest-tree。§10.1 的“建议 root/v4/FORMAT 内容明确为 …manifest-tree-1”据此仅保留“最终字符串值”这一条，其“树布局”含义以本条为准。

推荐固定扇出 64 的不可变 KV manifest tree，避免无限 parent checkpoint 链：

- BundleRef 记录 128-token 范围、rank/layout ID、payload ChunkRef；segment 拓扑单独存为不可变布局对象。
- 叶节点最多 64 个有序 BundleRef；内部节点最多 64 个子节点及 token/bundle range。
- append 新 delta 仅复制尾叶和祖先路径；已封闭子树共用。复杂度随新增 bundle 与树高变化，不重新序列化整段旧上下文。
- 分支从已有 root 复制尾路径；parent checkpoint 被 FIFO 淘汰不影响子树数据，因为子对象存活由图引用决定。
- linear/spec 仍表示每个检查点的完整可恢复状态。可以复用确实相同的对象 hash，但不能假设线性状态可由旧状态增量推导。
- 上层 ManifestRoot 保存 KV root、完整 linear/spec root、identity/prefix/length/layout/version、media/provenance。
- 同请求新 checkpoint 的 KV delta 与旧树合并是确定性的；同范围重复/缺口、交错 rank 不完整必须拒绝。
- reader 按树遍历输出与旧 Import 等价的 bundle/chunks。chunks 永远是数组，不能再犯单对象误写错误。
- 解析最大深度、节点数、引用数、字节数、token 范围都必须有硬界限和溢出检查；检测环/重复非法覆盖。
- 不采用“到某个深度再在请求线程 flatten”；如果实施者改成链式 manifest，必须先提供明确深度上限、GC 保活和重写峰值证明，不能自行更换本决策。

保持 STATE_ABI.version=4 的模型状态语义；存储 v4 与 state ABI v4 是不同概念。存储格式升级不能无理由改变模型数学 identity。

## 10. 新格式与持久化协议

### 10.1 版本隔离

建议 root/v4/FORMAT 内容明确为 fastllm-prefix-v4 manifest-tree-1。
旧 root/v3 的 packed-log-1/2 只读挂载。新记录 magic 与 v3 不同，不能保持相同 magic 却仅靠旁边文件猜摘要语义。

> **【2026-10-02 校订标注 5｜§10.1 只保留 FORMAT 字面值】**
> 该字符串**已按此落地且不改**（`include/utils/disk_prefix_format_v4.h:23`），但“manifest-tree”只是 **FORMAT 文本的历史命名**；实际 KV 布局已是 **Route B 块链**（见上方 §9 校订标注 4）。另：本基线只有 `packed-log-1`，无 `packed-log-2`，故首句“packed-log-1/2 只读挂载”中 log-2 部分**不适用本基线**（见 §5.1 校订标注 2）。依据：源码 + `PLAN-v3.md:38`。

#### 10.1.1 v3/v4 manifest 与根目录合同

不能继续用 Python 的单一 `FORMAT_VERSION` 同时表示磁盘格式、manifest 结构和 native 能力。合同固定如下：

- v3 旧 manifest 的 `format_version=3`、`encoding.container_version=3` 和 `FLKV3P01/FLKV3L01` 语义原样保留，旧程序仍走旧单根路径。
- v4 manifest 使用显式 `storage_manifest_schema_version=2`、`storage_format_version=4`、`encoding.container_version=4`；`state_abi.version=4` 仍表示模型状态语义，不能因存储升级改动。
- `SCOPE_VERSION` 是 Python 字段分类规则版本，不能当作磁盘格式。`target-state-v4` 是模型身份字符串，不能替换为 storage version。
- v4 writer 固定写 `<prefix_cache_dir>/v4`；legacy roots 是用户显式给出的 v3 根目录，逐个以只读 `LegacyV3Reader` 打开。不得扫描 base 目录猜 v3 根，不得让 v4 writer 复用旧 `Impl` 的写副作用构造函数。
- `writer_format`、`legacy_roots`、reader capability 属于 `runtime-only/storage-config`，不进入 `identity_keys()`、`family_identity` 或模型数学 hash；v3 reader 仍必须验证目录内 identity 与当前 manifest 匹配。
- 版本预检、能力预检、manifest 解析和 root 规划必须在创建 writer、`PrivateDirectory`、`Recover` 或写 FORMAT 之前完成。当前 `Ensure` 先构造 store 再检查 startup manifest 的顺序禁止保留。

容器头 4 KiB、记录起点 4 KiB 对齐；初始 packed payload 上限 16 MiB，单数据 object 8 MiB，单次 IO staging 总额受第 7 节限制。更小 file limit 必须进一步缩小 batch，不能先超限再补救。

记录头明确编码：
magic、format/record type、flags、header length、payload length、physical length、sequence、摘要算法/覆盖模式、digest、header CRC32。
全部定长整数 little-endian；reserved/未知 critical flags 拒绝，所有长度在分配前校验。
实施前在测试中冻结字节偏移和黄金文件，再写 writer；不能 native struct 直接落盘依赖 padding。

类型：
- OBJECT_BATCH：对象表与 payload（含 DATA、LAYOUT、KV_NODE、STATE_NODE 对象类型）。
- MANIFEST_PREPARE：checkpoint key、语义身份、root hash、依赖 batch 范围。
- MANIFEST_COMMIT：prepare locator、prepare digest、root hash、publication sequence。
- ERASE：checkpoint tombstone；防止恢复复活已淘汰 checkpoint。
- METADATA：启动/成本信息；不与模型 state raw tokens 混在一起。

### 10.2 摘要语义

- DATA payload 仍 SHA256，一份不可变对象写入时只算一次；对象清单存 hash 和 length。
- LAYOUT/NODE/ROOT 使用明确类型域的 canonical encoding 摘要，避免不同对象种类解释混淆。
- OBJECT_BATCH 的 record digest 只绑定对象表、类型、length/offset、record 语义，不能再扫描全部大 payload。
- PREPARE/COMMIT/ERASE/METADATA 对完整小记录计算摘要。
- CRC32 只检测头损坏，不能替代对象 SHA256。
- 写入时由受控 HashedChunk 传递已计算 hash；strict 模式可重算，但不能默认接受外部可变 buffer 的 hash 声明。
- 普通读取验证被使用的每个对象及表绑定；strict 读取验证涉及记录的全部对象；recovery/full rebuild 强制逐对象验证，不受线上 strict 开关影响。

### 10.3 写入/可见顺序

1. actor 获得对应 root 的 append lease，追赶上一发布序号之后的 durable tail。
2. 验证 prepared checkpoint 的完整依赖、身份、长度和 quota reservation。
3. 追加新 OBJECT_BATCH 和 tree/manifest objects。
4. 同步被修改的数据容器；新文件还要同步父目录。
5. 追加 PREPARE 和 COMMIT；同步控制日志/容器及必要目录。
6. 一个 SQL 事务应用新增 objects/graph edges、可见 roots、sequence、watermark、quota。
7. SQL 成功后发布只读索引视图及 COMMITTED 完成事件。
8. 最后释放 ticket 的持久化预算；host/GPU bytes 可在各自生命周期更早释放。

可以合并同一时刻已就绪的小批 checkpoint 的 sync/SQL，但不能为凑批额外 sleep；初始最多合并 3 个已就绪 checkpoint，配置和实测必须记录。
“append syscall 返回”不是 durable；“COMMIT marker durable”但 catalog 更新失败不等于任务没写过。

失败窗口：
- 数据未同步：不发布；
- 数据已同步但无有效 COMMIT：留下未引用对象，后续安全 GC；
- COMMIT 已同步、SQL 失败：进入恢复状态，重放并验证后再 ack；
- SQL 提交后 ack 丢失：按 key+root 幂等返回已有提交；
- 写/同步 EIO 不冒充内容损坏，不自动删除原文件。

### 10.4 RebuildIndex 的撕裂记录判定

`RebuildIndex` 不以“文件存在”或“最后一条 SQL 行存在”作为发布证据，而按以下顺序扫描 v4 容器和控制日志：

1. 先检查记录起点对齐、magic、format/type、header length、payload/physical length 的无符号溢出和文件边界；长度不可信时停止读取该记录，不能先按声明长度分配内存。
2. 完整记录再验证 header CRC、记录覆盖范围、对象表的 offset/length/type/hash；逐对象 SHA256 在 rebuild 中强制执行，不受线上 strict 开关影响。对象表摘要正确但 payload 缺失或 hash 不符，整条 prepare/commit 不可发布。
3. 控制记录必须满足 `PREPARE → COMMIT` 配对、prepare digest/root hash/identity/sequence 一致、sequence 单调且没有未知 critical flag。只有完整且同步过的 COMMIT 才能成为 live root；孤立 OBJECT_BATCH、未提交 PREPARE 和无引用对象进入待 GC 集合。
4. 文件尾部若是明确的短写/未完成记录，扫描到最后一个有效边界后将其分类为 `UNCOMMITTED_TAIL`，不把它的对象或 root 发布；若尾部看似完整但 CRC/digest/sequence 不一致，分类为 `CORRUPT_CONTROL` 并 fail closed，不能静默跳过。ERASE/tombstone 无法判定时同样 fail closed，防止已删除 root 复活。
5. 先在新临时 catalog 中重建 objects/edges/roots，再关闭所有 cursor/statement、同步临时 catalog 和父目录，最后原子替换 catalog。只读挂载或原始旧目录恢复不得就地截断、删除或覆盖；需要清理未提交尾部时另走已授权的维护动作。
6. 若 COMMIT 已同步但 catalog 缺行，rebuild 从控制日志重新应用，重复应用按 `(identity,key,root_hash,sequence)` 幂等；若对象同步失败、控制日志损坏或 root 图覆盖不完整，结果是 `RECOVERY_REQUIRED`，不是 `COMMITTED`。

这套判定把“物理字节完整”“控制意图完整”“索引可查”三件事分开，直接覆盖掉电发生在对象写、目录同步、COMMIT 同步、SQLite 事务和 ack 之间的每个窗口。

## 11. 提交索引、锁和 GC

### 11.1 Actor 与数据库

- 每 canonical root 的 target/encoder 共享一个 CommitActor；maintenance 也通过 actor 请求目录变更。
- 一个 actor 线程持有一个持久 writer connection，prepared statements 复用/reset，不能每 chunk 打开 DB。
- Schema/临时 staging 表只在初始化或迁移阶段创建；热提交只做 DML，不 DROP/CREATE 表。
- 重放 event 先按有界批读到内存，关闭 SELECT cursor，再执行 Apply。不能持 cursor 改 schema。
- 禁止先序列化 state 又立即从盘 ReadChunks/ParseState 构造同一个在线提交；使用已验证 typed PreparedCheckpoint。Recovery 独立解析日志，不能借用在线内存证明。
- catalog 只是投影这一点现系统已具备；重写的收益来自增量图、连接复用、生命周期和日志/索引事务边界明确化。

`journal/control log` 与 SQLite 的边界必须写死：journal 保存对象/manifest 的发布顺序和 durable watermark，是 `RebuildIndex` 的权威输入；SQLite 只保存查询用的 objects/edges/roots 投影，不复制 payload。`COMMIT` 在数据容器、控制日志和需要 durable 的目录同步完成后才允许进入恢复可见集合；SQLite 事务失败时保留 durable journal，下一次 rebuild 幂等补齐投影。SQLite `WAL`、`synchronous=FULL/NORMAL` 和 `checkpoint` 模式要作为配置和 profile 输出，不能把“事务返回成功”统一叫 durable。

CommitActor 的单写者约束只保护同一 canonical root 的 sequence、预算和发布顺序；它不是把所有 180 MiB 数据串成一个临界区。对象写入/哈希在 actor 外完成，actor 只验证引用并追加已准备对象和小型控制记录。若 actor queue 或 `catalog_apply_ms` 成为新的持续瓶颈，先按 root 分片并保持每 root 单 actor，禁止直接多 writer 共享同一 SQLite/append log。

### 11.2 多进程与锁序

不无声删去原多进程安全能力：
- 同进程：单 actor。
- 跨进程同 root/v4：后台 actor 在提交批次持 .append 文件锁；全局同一时刻只有一个提交者。进锁后刷新 generation/尾日志，不能信任旧 in-memory 去重视图。
- reader 使用一致性快照和 lifecycle shared lease；不获取 append exclusive。
- GC/rebuild 先取得 lifecycle exclusive，再取得 append lease；正常提交取得 lifecycle shared 再 append。禁止逆序。
- maintenance 获取 exclusive 用非阻塞尝试，不可持 append 等 reader 释放。
- 请求线程不获取这些文件锁；如果 lock/SQL 延迟超阈值，计入 commit wait，不能隐藏为模型计算。
- SQLITE_BUSY(5) 与 SQLITE_LOCKED(6) 分别诊断。LOCKED 通常是同连接活动语句/共享缓存问题，不能把 busy_timeout 当修复。
- 不把 reader 永远“不影响 writer”当保证：长读可能阻碍 WAL checkpoint/GC，需记录 WAL 和容量压力。

### 11.3 索引与增量引用

建议新增 graph_nodes/edges/roots，保留 checkpoint 查询需要的 prefix/identity/length 索引：

> **【2026-10-02 校订标注 6｜§11.3 索引投影的实际对应关系】**
> 实际落地的投影以 **`blocks(chain_key, parent, object_hash)`**（Route B 的块链边）取代了原文设想的 `graph_nodes/graph_edges`；catalog 里 `blocks` 表即“块 → 父键 + 对象哈希”的投影，审计脚本也以它与控制日志独立重建的块边对账（`evidence/tools/ssd_audit_cache_v4.py` 头注释与 `check_route_b_root`，`:10-14`、`:393`）。对应关系：
> - `graph_nodes(node)` → 块对象/状态对象本身（不再单列节点表；对象表 `objects(hash,kind,bytes,offset,…)` 已经承担节点登记）；
> - `graph_edges(parent_hash,child_hash)` → **`blocks.parent`（父块键）+ `blocks.chain_key`（本块键）**，外加 `blocks.object_hash` 指向块内容对象；
> - `roots(identity,key,root_hash,…)` → **保留**：v4 root 对象仍是紧凑 state JSON（含 `chain_tip`/`block_count`/`chained_tokens`/`block_tokens`），`roots` 投影继续按 identity/key 发布。
> `objects`/`roots`/immutable records/watermark/reservation 等其余各行**未变**。依据：`src/utils/disk_prefix_cache.cpp` 的 `BuildBlockChain`/`ParseBlockRow`/`ChainBlocks` 与 catalog `blocks` 读写路径；审计脚本对账实现。
- objects(hash,type,container,offset,bytes,verified_generation)；
- graph_edges(parent_hash,child_hash)，记录已验证对象关系；
- roots(identity,key,root_hash,length,prefix,provenance,sequence)；
- immutable records/events、watermark；
- reservation/control/GC credit。

新增节点首次入库才增加其出边。发布 root 增加 root 引用，不再为每个 checkpoint 展开并插入所有历史 KV refs。
重复边的“位置和顺序”保存在节点内容；GC 图只负责可达性，不用 SQL 去重误删布局重复项。
prepared statements/参数绑定或初始化好的 temp staging 均可；不构造无限长 SQL 文本、不在重放过程中动态 DDL。

### 11.4 配额、删除与压缩

- quota 包含数据、对齐 padding、manifest、catalog/WAL、在途 reservation、删除/压缩所需信用。
- 预约在写之前；数据-before-metadata 不允许写完才发现超配额。
- FIFO 删除 checkpoint 先持久化 ERASE，再删除 root 引用；有子检查点/reader/ticket 仍引用的节点不能释放。
- GC 对 root 图做增量计数或 mark/sweep；新 root、in-flight root、reader epoch 都是保活根。
- 压缩复制活对象 → 同步 → 更新位置索引 → 读者退出旧 epoch → 删除旧容器。
- 不能复用当前临时 refs 表补丁绕过真实对象位置边界校验。
- 每次 flush 遍历全目录计算 PhysicalBytes 的成本要从热路径移到计账/启动核对；异常时真实占用超过预算必须报告，不能把账面值当真实值。

## 12. 旧读路径兼容（实施前决策门 D2-legacy）

默认提案：新工作根目录写 v4；需要命中的旧 v3 根以显式 legacy_roots 只读挂载。哪些旧根需要挂载由用户给定，不能扫描整个磁盘自动接入。

- 新根与旧根不能是同一有写副作用实例。
- LegacyV3Reader 使用 SQLITE_OPEN_READONLY，不调用旧 Impl 的 Recover、PrivateDirectory、ReapDeadWriters、PutMetadata。
- 旧 catalog 缺失或损坏时报告 legacy_rebuild_required；只在授权的副本上重建，不改原始旧目录。
- 已确认冻结、无外部 writer 的旧目录才可采用 immutable SQLite 模式；不能对正在变化的库误用 immutable=1。
- 兼容 reader 保留 packed-log-1 全记录摘要规则；packed-log-2 表摘要 + 逐使用对象 hash。对 log-2 做恢复或安全导入时强制全对象验证。
- 同时命中 v4/v3 时按有效最长 prefix、identity/provenance/encoding 合法性选择，并打印实际 backend。不能只验证 RAM hit。
- v3 parent → v4 分支：后台按需读取并验证旧 refs，在 v4 内落成独立对象/树再提交；不产生指向可被外部 GC 删除的裸旧 offset。旧目录仍不修改。
- 旧程序不能读取 v4，但应拒绝/忽略未知新目录而不污染它；回退使用旧程序+旧目录。
- storage format 版本与模型 state ABI/数学 identity 分离。当前 persistent_prefix.identity_keys 主要依赖 target/state_abi/dtype；“只要库 hash 变旧缓存就必 miss”的旧说明不准确，必须比较实际 identity manifest。
- 旧 v3 目录不会被“原地升级”：v4 writer 只写新 root/v4，legacy reader 只读旧 root/v3；需要迁移时从旧目录逐对象验 hash 后在**新的** v4 目录重新提交。迁移中断只留下 v4 未引用对象，不能改变 v3 命中结果。
- v3 的 packed-log-1/2、catalog schema、容器 magic 和旧程序回退路径都保留；v4 新 magic/format/identity 不得复用 v3 行让旧程序误读。若当前缓存目录只提供 v3 而未显式加入 `legacy_roots`，新服务报告 miss/未挂载来源，不扫描整个磁盘猜测旧目录。
- 兼容验收至少覆盖“旧程序读 v3”“新程序 legacy_ro 读 v3”“新程序写/读 v4”“v3→新 v4 副本迁移”“新程序读到损坏 v3 时只报错不写回”。任何一项失败都不能把“旧目录仍存在”写成兼容通过。

## 13. 初始化、Python 接线与关闭

修改外部接线时必须一起检查：
- tools/fastllm_pytools/persistent_prefix.py 的 FORMAT_VERSION、encoding、closed EXECUTION_FIELDS；
- tools/fastllm_pytools/util.py/CLI parser；
- tools/src/pytools.cpp 的版本/配置/等待接口；
- qwen3_5_persistent.inc::Ensure 的 format_version/container_version/state_abi 检查；
- tools/fastllm_pytools/llm.py、server.py；
- build 目录实际加载的 ftllm Python 副本。

新增配置只限 backend storage version/legacy_roots/已拍板过载策略；记录 scope，不随意把 worker、缓存容量等运行参数加入数学 identity。未分类 CLI 必须启动测试就拒绝，不能上线才发现。

### 13.1 Python/native 版本协商合同（P2/P3 硬门）

当前 `get_persistent_prefix_cache_version()` 的单整数语义必须保留：旧程序看到返回 3 时仍表示 legacy v3 persistent-cache ABI，不得改成返回 4，也不得把它解释成“所有支持的存储版本”。新增 ABI：

```cpp
enum PersistentPrefixStorageCapability : uint32_t {
    READ_V3  = 1u << 0,
    WRITE_V3 = 1u << 1,
    READ_V4  = 1u << 2,
    WRITE_V4 = 1u << 3,
    STORAGE_CONFIG = 1u << 4,
};
extern "C" uint32_t get_persistent_prefix_cache_storage_capabilities();
extern "C" int set_persistent_prefix_cache_storage_config(const char *json);
// 诊断扩展（非协商合同必需，失败原因诊断用）：
extern "C" const char *get_persistent_prefix_cache_storage_config_error();
```

`set_persistent_prefix_cache_storage_config` 的 JSON 至少包含：

```json
{"writer_format":4,"legacy_roots":["/path/to/exact/v3/root"]}
```

未知字段、重复 root、不可读 root、writer capability 不匹配都必须在 native 创建任何 writer 之前失败。`legacy_roots` 中的每一项是包含 v3 `FORMAT`/catalog 的**精确根目录**，不是可自动扫描的父目录。

Python 接线固定为：

1. 保留 `FORMAT_VERSION=3` 只用于旧 v3 序列化兼容；新增 `STORAGE_FORMAT_V3=3`、`STORAGE_FORMAT_V4=4`，不能再让一个常量承担两个语义。
2. 新增 `--prefix_cache_storage_version {3,4}` 和可重复的 `--prefix_cache_legacy_root PATH`，两者登记进 closed `EXECUTION_FIELDS`，scope=`runtime-only`、category=`None`，并在 execution 记录下归入 `storage-config` 子组；它们不进入 `identity_keys`。
3. 请求 v4 时必须找到新 capability symbol，并同时具备 `WRITE_V4|STORAGE_CONFIG`；缺 symbol 或能力不足时明确报“实际加载的 so 不支持 v4 writer”，不能静默退回 v3。
4. 只有请求单根 v3 且没有 legacy roots 时，才允许新 Python 对旧 native 缺少新 symbol 的情况回退到旧单值 ABI；请求 v4 或 legacy roots 一律 fail closed。
5. Python 先做 capability/config 预检，再构造 semantic manifest，再调用 manifest setter 和 storage-config setter；环境变量 `FASTLLM_PREFIX_CACHE_MANIFEST_VERSION=3` 不能继续充当 v4 storage version。v3 兼容路径可临时保留该旧环境变量，v4 路径必须使用新的 storage config。
6. native `Ensure` 先解析 storage config、manifest schema、state ABI 和 root 规划，再打开 v4 writer 或 v3 readers。v3 reader 不调用旧 `Impl` 的 `PrivateDirectory/Recover/PutMetadata`。

三个版本允许不同且必须分别比较：v4 storage format、v4 manifest schema、state ABI 4；`state_abi` 不因 storage format 变化而改值。测试必须覆盖旧 Python+旧库、新 Python+旧库 v3 fallback、新 Python+旧库 v4 拒绝、新 Python+新库 v4 写/v3 只读。

关闭顺序：
1. 停止 HTTP 新准入、让已有推理请求退出；
2. CloseAdmission，固定 drain generation；
3. 排空所有 accepted tickets、encoder、metadata、提交与 completion；
4. Wait 返回必须包括 GPU lease、host credits、pending owners 全归零；
5. 再销毁 CUDA/model、actor/worker 和数据库。
6. 服务现有 drain timeout=30s 保持；超时显式失败/保留日志，不无限等、不打印成功。测试脚本的进程退出等待与 native drain timeout 分开记录。

Wait 的“队列为空”不能替代真正完成：计入 active copy/hash/commit、未 ack、未释放 page、控制记录。后台慢盘或 EIO 必须经过故障测试，不把未提交对象当作完成。

## 14. 观测与验收计数

按 ticket 输出并持久化结构化结果：
- request ID、sequence、key、累计 tokens、delta tokens、checkpoint interval、backend format；
- generated/admitted/joined/already_durable/failed/degraded/committed；
- capture_cpu_ms、capture_background_wait_ms（不得有）、queue_ms、D2H wall、hash CPU sum、hash critical wall；
- pinned slot acquire/wait/reuse、host credit acquire/release、page lease release event、owner/waiter 数量；
- record_hash_bytes/ms、metadata_encode_ms、catalog_apply_ms、journal_append_ms、data_sync_ms、control_sync_ms、dir_sync_ms、sqlite_sync_mode、commit_wait_ms、service_ms、end_to_end_ms；
- unique useful bytes、physical bytes、record count、DB open count、sync count；
- current/peak jobs、retained host bytes、pinned GPU bytes/rank、GPU pin retention时间；
- shutdown admitted/terminal/credit balance、restore 来源及校验模式、rebuild classification（valid/UNCOMMITTED_TAIL/CORRUPT_CONTROL/RECOVERY_REQUIRED）。

计时口径：
- service_ms：后台开始处理到 durable/indexed ack，包含内部等待，不能只把若干 CPU 段相加；
- `DURABLE`：对象/manifest 数据和控制记录完成约定的同步；`INDEXED`：SQLite 投影事务完成；`COMMITTED`：两者都完成并已发 completion。三者不能用一个“write done”日志混淆；
- end_to_end_ms：从 Capture 接受到 ack，包含排队；
- hash CPU sum 不当作墙钟；
- 并发 profile 不使用全局 reset；
- expected 从预定义 checkpoint 边界及 native capture 事件得到，包含媒体/分支强制点。不能仅用 enqueued==committed，因为入队前就可能丢点。
- 0 skipped、0 degraded、0 capture wait、expected unique==durable unique 必须同时成立。

## 15. 文件/API 归属，避免多个 AI 修改冲突

建议新增少量职责明确文件；具体命名是本规格的一部分：

| 文件 | 归属与任务 |
|---|---|
| include/utils/disk_prefix_write_coordinator.h | ticket/预算/完成事件接口，先冻结 |
| src/utils/disk_prefix_write_coordinator.cpp | 通用调度、固定 hash pool、FIFO、去重，不包含模型数学 |
| include/utils/disk_prefix_format_v4.h、src/utils/disk_prefix_format_v4.cpp | 格式解析/编码、tree、恢复校验，共用解析器 |
| include/utils/disk_prefix_storage_config.h、src/utils/disk_prefix_storage_config.cpp | v3/v4 storage capability/config 解析、writer_format 能力检查、legacy root 结构校验与 root 规划；不依赖写 cache 实现（§10.1.1/§13.1） |
| include/utils/disk_prefix_legacy_v3_reader.h、src/utils/disk_prefix_legacy_v3_reader.cpp | v3 只读 facade：FORMAT/catalog 校验 + SQLITE_OPEN_READONLY 列举与 identity 比对；禁止 PrivateDirectory/Recover/PutMetadata（§12） |
| src/utils/disk_prefix_cache.cpp、include/utils/disk_prefix_cache.h | 单 actor、catalog、GC、v3只读/v4派发；同一负责人修改 |
| src/models/qwen3_5_persistent.inc | adapter/immutable snapshot provider，去掉请求侧等待/IO |
| src/models/qwen3_5.cpp | Capture 调用移出 snapshot 全局锁，其余 native状态计算保持 |
| tools/fastllm_pytools/{persistent_prefix.py,util.py,llm.py,server.py}、tools/src/pytools.cpp | 版本/配置/drain/统计一致接线 |
| CMakeLists.txt | 新组件和 CPU 测试目标接入，最后由集成者集中改 |
| test/basic/test_disk_prefix_cache.cpp 等 | 格式/恢复/预算/调度行为测试 |
| test/api/test_persistent_cache_drain.py 等 | 可执行调用/超时/退出测试，不能只 assert 源码含字符串 |
| 项目根 测试/ssd_write_acceptance.py、ssd_audit_cache.py | 统一runner与独立审计，纳入受版本控制副本/manifest |

默认由一个执行 AI 顺序完成。下面的工作包支持交接，不自动授权派子代理。若用户批准并行 agent，存储/索引包只能一个 agent 改 disk_prefix_cache.cpp，其他包按新增文件工作；公共头/CMake/最终合并由一个集成者拥有。不要照旧草案让 A/C 同时修改同一文件。

## 16. 工作包、依赖和阶段性 Git

“一次性实现、一次性验收”指先收敛全部实现，再对冻结产品版本运行一套矩阵；不是承诺任何代码第一次编译必过，也不是把 CPU 单测放到最后才发现恢复错误。

P0：读本规格/保护规则/经验；核对脏测试和当前资源；建立隔离 worktree及基线快照。产出 source/library/config manifest、回退清单。
P1：先定义接口、日志黄金文件、预算/FIFO/失败合同和 CPU 回归。保留能复现当前失败的测试。
P2：完成格式、tree、catalog actor、恢复、quota/GC；同批完成 v3只读 facade。
P3：完成模型 adapter、D2H/hash、非阻塞 TryAdmit、生命周期、Python drain/版本接线。
P4：集成审查；CPU/TDD/编译问题在这里处理。所有产品改动收敛后建立“候选冻结”提交，保存库与源码 SHA256。
P5：运行第 17 节同一冻结版本的完整矩阵。每次服务中合并能共存的场景；性能采样期间不同时跑磁盘审计抢资源。
P6：完整结果、资源清零、文档和经验提交。全部前置达成且用户仍批准最终验收后才执行一次 250K。

阶段 Git：
- 一个提交一个连贯变更：接口/测试、存储核心、模型接线、验收证据/说明。
- 允许阶段提交，但不能把未通过候选标成稳定成品。
- 不 amend/rebase/squash 既有历史；不 push origin、不动 master。
- 正式矩阵中若发现代码问题，必须准确标该候选失败、先保存证据；只有有明确诊断和仍在授权范围内才修。改变产品后旧矩阵不得继承为新版本通过。
- 不为每个小改动都重启大模型；CPU测试先截获接口/格式/锁错误。
- 重复同一错误而无新诊断时立即报告，超过三次无有效进展不得继续盲试。
- 阶段汇报至少覆盖“已证据通过/未验证/失败/下一门槛”；超过约一分钟持续工作给简短状态，但不在加载时谎称请求已发送。

## 17. 测试规格：CPU 在前，一套冻结 GPU 矩阵

### 17.1 必须先有的 CPU/故障测试

格式与兼容：
- v3 log-1、log-2、v4 黄金记录读取；未知格式拒绝且原文件不变；
- chunk 必须 array；整型/长度溢出、table bounds、coverage、坏 hash/CRC、环/越界 tree；
- hash 输入生命周期；强制线程交错，在 future 完成前不得 move/reuse；
- 旧/新同语义返回规范化 state 相同；raw tokens 不落盘。

持久性：
- payload 字节损坏但清单 digest 正确：默认 rebuild 也必须排除相关 checkpoint；
- payload/header/prepare/commit 各边界截断；
- 每个 failpoint 退出后恢复；COMMIT synced但SQL未完成可幂等重放；
- 分别注入 data write、data sync、directory sync、PREPARE、COMMIT、SQLite commit、ack 丢失；逐项检查 `DURABLE`/`INDEXED`/`COMMITTED` 是否符合定义；
- RebuildIndex 对短尾、CRC 错、digest 错、sequence 回退、未知 critical flag、ERASE 不明和对象表覆盖缺口分别得到 `UNCOMMITTED_TAIL` 或 fail-closed，而不是静默跳过；
- EIO/ENOSPC 不作为“坏数据可删”的证据；
- SQLite 损坏/缺失在测试副本重建；
- ERASE 损坏或不明 header 不得复活已淘汰 root；
- recovery 遇到无法判断是不是 tombstone 的控制日志损坏时 fail closed 保留原文件，不能“跳过继续”；
- active cursor + temp DROP 的 code=6 用例；新路径不做该 DDL；
- 重建使用临时 catalog，校验/sync/关闭所有 statement 后原子替换并同步目录。

调度与资源：
- owner失败、waiter有/无快照、cancel、Stop、多个namespace同root、跨进程竞争；
- 同请求先后任务乱序完成，只能有序发布；
- HostLimit 接近下限仍有完成窗口，无死锁；
- page lease 每个只释放一次；D2H结束前不能释放，hash结束前不能回收hostbuffer；
- K 个 pinned slot 循环交错：慢 CUDA event、哈希慢、CommitActor 慢、owner 失败、取消和 waiter join；证明 slot/credit/lease 不提前复用、不双重释放、不无界增长；
- Capture 调用栈没有持模型锁等后台；
- 字节预算不下溢，计数归零，dedup表不会无界增长；
- 高压时按已批准 D1-overload 策略返回，不伪造成功；
- quota、root sharing、FIFO删除parent而子仍有效、压缩与reader并存。

这些故障只作用于新建测试夹具，保留失败夹具。不得在用户旧缓存上制造损坏。所有临时目录由 TMPDIR 指向项目内；不要运行仍把路径写死 /tmp 的旧测试二进制。

### 17.2 GPU矩阵

固定同一候选、同一模型/参数/输入来源、每轮独立新写目录：

| 场景 | 轮次/判据 |
|---|---|
| 文本16K、32K，interval2048 | 各3轮；S1比较输入相同、prefix隔离；统计所有checkpoint和32K尾部 |
| 三路不同前缀32K（文本及历史多模态复现） | 至少3轮目标压力；不能拿文本替代已出问题的多模态 |
| 三路相同前缀32K | 验证唯一提交数、重复导出次数、内存命中与持久化去重分别记录 |
| 多模态首/中/尾 | 三场景并行构造；写完只为命中重启一次；restored/cached/spans和DFlash完整 |
| 真正interval4096的16K/32K | 明确切换interval，其他配置保持；单独核算真实delta bytes/产生节拍 |
| 旧v3兼容与新v4 strict | 用能辨别来源的prefix，日志证明从SSD恢复，不能RAM hit代替 |
| shutdown | 响应结束即发正常停服信号，证明native drain本身排空；不能先脚本等完再当drain压力验证 |

不兼容的配置/重启阶段按依赖顺序执行；同服务能运行的场景合并。独立审计在相应服务停止后读取目录，避免DB并发变化和审计抢性能资源。

历史固定3场景脚本会覆盖 build-ssd/mm-scenes-history.json。新runner必须提供 run-dir 独立历史路径或在隔离模块实例中指定新路径，不能覆盖旧证据。

### 17.3 硬门槛与建议余量分开

用户硬门槛：
- 所有应生成唯一检查点可恢复；目标负载 skipped/degraded/failed=0；
- interval2048 单检查点处理 ≤1.72s（原约110 MB/s）；不是只选首个或中位；
- 真正interval4096按实测增量字节验 ≥149 MB/s 及其产生节拍；
- 请求路径无后台等待，队列没有持续正斜率；
- 独立逐对象/全记录/refs/tree审计，三轮目录全部通过；
- 三场景重启命中、strict、故障恢复通过；
- KV总容量/单请求上下文配置没有偷改，实际保留峰值完整报告。

> **【2026-10-02 校订标注 7｜§17.3 用户硬门槛：当前均未达成】**
> 截至 2026-10-02 真机 r9（`evidence/machine-accept-20261001/random-seg-run9.log`）：
> - **零丢点未达成**：B 段累积至约 25.6 万 token 的过程出现 **skip=9**（`B07 skip=3 … B13 skip=9`，`random-seg-run9.log` 尾段）；
> - **重启命中未达成**：重启恢复实测 **143,360 token**，目标 **≥250,000**（`PLAN-v3.md:60`：“当前 56%＝143,360/256,026”）；
> - 该轮 `审计 returncode=1`（`random-seg-run9.log`），独立审计亦未通过；
> - 作为对比，r8（`R8-RESULT.md`）曾首次通过“重启命中 + 独立审计”，但重启命中仅 **47,104 token**（`R8-RESULT.md:13`），远低于 250,000。
> ⇒ 本节各项硬门槛须标注为**未达成**；任何汇报不得据旧数据称“已达标”。依据：上述两份证据文件 + `PLAN-v3.md:20,60`。

工程建议余量（需随实施范围确认，不伪装成用户原要求）：
- 后台可持续处理速率留至少20%余量，commit控制面P95目标≤300ms；
- Capture/TTFT/TPOT 不出现有意义退化（以同输入至少3轮、实际时序和方差报告，不能只用输出1 token证明解码性能）；
- 在每种固定负载分别报告全样本 median/P95/max、尾部与首部；超线逐样本列出原因，不能隐藏在平均值中。

**可持续性口径（2026-09-29 用户批准追加，与 1.72 s 及格线并行生效）**

1.72 s 只是"不丢点"的**及格线**，不等于可持续：按 §0 第 1 条与 §7.4（λ>μ 时队列按 (λ−μ)t 增长，有限内存终将耗尽），验收必须额外报告：

- **生产节拍 λ**：目标负载下每个检查点的产生间隔（实测，例：32K/interval2048 → 15 个检查点 / 20.70 s ≈ **1.380 s**）；
- **消费能力 μ**：单检查点持久化耗时，取**全样本 max/P95，而不是中位**；
- **判据**：**μ ≤ λ / 1.2**（留 ≥20% 余量），且**尾部 max 不得超线**；同时报告队列/保留字节的**高水位**与是否出现持续正斜率；
- 有限测试不能证明无限稳定：必须写明目标请求数/持续时间与生产、消费速率。

参考实测（2026-09-29，v4 候选，`diag-hashpool`）：λ≈1.380 s、μ≈1.737 s → 每检查点净积压 **0.357 s**（15 个 ≈5.4 s，与实测排空多出 7.1 s 吻合）→ **可持续线 = 1.150 s/检查点**，当时距该线还差 587 ms。**擦线过 1.72 s 不得称为"解决"**，脉冲负载下必然复发。

理论上有限测试不能证明无限持续稳定；必须报告目标请求数/持续时间、生产/消费速率和高水位。

### 17.4 独立审计必须真正独立

不要只改原审计的摘要范围就宣布新协议安全。独立 Python 解码器按黄金格式验证：

- 所有 record 类型，包括COMMIT/ERASE/METADATA，不只是 objects 表引用的 packed records；
- 全对象内容SHA、清单摘要、长度/offset、CRC和record覆盖；
- prepare/commit绑定、sequence/tombstone顺序；
- checkpoint root可达图、完整KV token/rank/layer覆盖；
- linear/spec shape/字节数、规范化chunks数组；
- catalog和从journal独立推导的live roots/edges一致；
- 活动lease/pins/孤儿判定有解释，不直接把未被checkpoint refs引用的metadata判泄漏。

> **【2026-10-02 校订标注 8｜§17.4 审计脚本已适配块链 root】**
> 已适配：受版本控制的权威副本为 `evidence/tools/ssd_audit_cache_v4.py`，**md5 `6decdc64e23a5f784f4b72c66be1bf7c`**（2026-10-02 实测；该副本已取代 `evidence/tools/` 下过期副本，提交 `44352e25`“工具：审计脚本适配块链式 root + 验收 runner 契约补齐”）。
> 适配内容：识别 Route B 的 state root，沿 `blocks` 链逐块校验链键重算、parent 连续（首块=创世种子）、token 连续覆盖、块内 layer/rank/begin/tokens 自洽、块对象 SHA 与对象表一致、linear/spec 引用长度，并从控制日志独立重建块边再与 `catalog.blocks` 对账；**旧扁平 ObjectList 校验逐字保留**。
> 实测证据：**三种坏块注入（伪造 parent、块字节翻位、只改 catalog 边）全部 FAIL**；**42 个真实扁平目录的新旧判定集合逐一相同（8 OK / 34 FAIL）**。依据：提交 `44352e25` 提交信息 + 工具头注释；`md5sum evidence/tools/ssd_audit_cache_v4.py`。

### 17.5 最终250K

只有上述冻结版本全部通过且原授权仍适用，才执行一次250K最终验收；不是256K。记录实际prompt_tokens及API limit，避免模板使请求超262144。
若前置未通过，不启动；若最终失败，保留证据、明确未完成，不再偷偷重复250K。
本方案落盘阶段未执行任何250K。

## 18. 启动、构建与验收操作入口

以下是实施后使用的操作规格，不是本次已执行动作。

### 18.1 构建/实际加载

- 激活现有 fastllm5 环境，使用其Python与SQLite依赖，C++编译器按现有 /usr/bin/c++ 配置。
- 环境历史有 fastllm6/fastllm5 两种记录，执行者必须记录 CONDA_PREFIX、CMakeCache 和 Python executable；不得自行安装系统依赖。
- 新 worktree 必须建立自己的 CMake build目录；不能复用源目录绑定在原仓库的旧CMakeCache。
- 保持 CUDA/NUMA、TP4、FP8 参数。新目录配置所需完整 -D 选项从旧CMakeCache及已验证构建命令提取，保存为 configure.json；缺任何关键项先诊断，不猜。
- 目标 fastllm_tools 和新CPU测试一次集中构建；输出日志保存在run-dir。
- 不重链/覆盖 build-fastllm，不在此方案落盘阶段覆盖 build-ssd 现库。
- 接入验收只指向新 worktree/build 的 PYTHONPATH。运行时用 /proc/PID/maps 和模块 __file__ 核验库及Python副本，不只看“编译成功”。

### 18.2 固定复现参数

以项目根 测试/ssd_write_acceptance.py 的 environment()/server_cmd() 为已实测参数来源：
- CUDA_VISIBLE_DEVICES=0,1,2,3,4；CUDA_DEVICE_ORDER=PCI_BUS_ID；
- FASTLLM_ACTIVATE_NUMA=ON；FASTLLM_NUMA_THREADS=27；
- FASTLLM_DFLASH_DRAFT_DEVICE=4；FASTLLM_CUDA_DFLASH_TP_BACKBONE=force；
- FASTLLM_MULTIMODAL_PREFIX_CACHE=1；FASTLLM_CUDA_SERVING_WARMUP=1；
- PYTHONUNBUFFERED=1；PYTHONDONTWRITEBYTECODE=1；
- FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1；FT_TOOLCALL_COMPAT_MODE=1；
- TMPDIR/CUDA_CACHE_PATH/XDG_CACHE_HOME/TRITON_CACHE_DIR 全部在项目内；
- --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3；
- --prefix_cache true --prefix_cache_checkpoint_interval 2048 --prefix_cache_checkpoint_jobs 8 --prefix_cache_host_limit_mb 2048；
- --prefix_cache_disk_gb 64 --prefix_cache_restore_policy always --prefix_cache_dir <每轮新目录>；
- 重写版 v4 验收另显式传 `--prefix_cache_storage_version 4`，并按 D2-legacy 决策逐项传 `--prefix_cache_legacy_root <精确v3根>`；未拍板前不能自行填 legacy root；
- --speculative_algorithm dflash --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2；
- --image_embedding_cache 2g --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem --host 0.0.0.0 --port 8080；
- 模型 /mnt/nvme/Qwen/Qwen3.8-27B-FP8，只读。

这些是既有验收配置，不可称为全部原生默认。仅在指定4096 case改interval，strict重启改strict环境；除此不能逐轮调jobs/host/并发/timeout来凑通过。

### 18.3 统一runner交付要求

执行者应实现并版本控制一个 runner（建议 test/ssd/run_write_core_acceptance.py），不是临时 heredoc 拼接大脚本。接口规格：

~~~text
--run-dir <全新项目内目录>
--repo <待验收worktree>
--library <明确so>
--baseline-manifest <S1证据或匹配基线>
--rounds 3
--sizes 16384 32768
--matrix write-core
--resume-from <失败阶段，仅runner错误且产品指纹完全相同才允许>
--final-250k <仅前置汇总全部通过才可用>
~~~

以上runner尚未存在，接手者必须实现；禁止把本命令当现在就能运行。

runner必须：
- 请求文件/预token化/图片base64/编码检查在模型启动前完成；prompt.txt按已知UTF8/GBK解码；
- 输入符合16K/32K，记录实际prompt长度、模板hash、输入hash；
- 每阶段状态文件 new/running/passed/failed，不覆盖旧报告；
- 完整库/源码/config hash绑定每项结果；
- 启动前检查 pgrep -x ftllm、8080、GPU，已占用则停止，不能请求别人的服务；
- 只对自己保存的PID发送SIGTERM；finally停服+检查资源；
- startup失败也进入finally，不让启动函数抛错绕过收尾；
- 用实际日志就绪+PID/maps匹配，不用端口存在代替本实例就绪；
- 旧版本passed不可在新库下复用；resume只跳过同一冻结产品且同输入已通过项；
- 生成 summary.json、资源记录、审计报告、请求响应、逐ticket表、failed原因。

### 18.4 收尾

每次需要停服的阶段执行正常关停，然后：
pgrep -x ftllm 没有结果、ss确认8080无监听、nvidia-smi确认10卡无测试进程且显存归零。
沙箱看不到netlink/NVIDIA时，不得把权限错误解释成“无人运行/驱动坏了”。使用获准的宿主机查询；无法查证就标“未验证”。
不得使用 pgrep -f/pkill -f 自匹配清理，不动其他用户进程。

## 19. 收益、代价、风险与退出条件

| 选择 | 代价/风险 | 可预期收益 | 决策 |
|---|---|---|---|
| 只增jobs/Host/GPU pin | 小改动但增占用，持续过载仍堆积 | 缓冲时间变长，不增加后台可持续速率 | 不作为修复 |
| 继续逐点修改现候选 | 短期改动少，但有等待、owner、恢复边界交错 | 可以继续提速，不能仅靠局部耗时确认架构完整 | 不选为当前执行路线 |
| 本方案核心重写 | 中高；数据持久性/GC/生命周期测试成本不可省 | 去掉重复大摘要、累计metadata重做、请求侧IO等待，明确所有权与恢复 | 推荐 |
| 连模型捕获/恢复/旧数据全部重写 | 极高；数学状态、媒体、兼容全重测 | 目前没有证据说明多出的范围能增加必要收益 | 不推荐 |

收益必须标注：
- 已实测：D3摘要缩小有效，真实state的紧凑序列化微测有效。
- 设计预期：不可变增量树消除每checkpoint重建全量metadata；固定pool和actor降低争用；生命周期解耦避免等待后台。
- 未实测：重写后的具体毫秒、吞吐、TTFT、250K稳定性。不得承诺“必达几GB/s”。
- 既有D3数据并不属于73605最新库，更不属于未来重写版。

工程工作量估计：单名熟悉项目工程人员约 6–11 人日（实现/集成3–6，故障与兼容2–3，统一实机验收1–2）。这是规划估计，不是AI墙钟时间承诺。外部依赖/环境/未决策略会改变时长。不能以“只需修一个锁”给完整重写几分钟承诺。

退出/拍板点：
- D1-overload 过载策略不一致、D2-legacy 旧根挂载未知：停在对应接线，不自选；
- 单提交者实测仍达不到目标：先给计时证据，不能直接加更多writer；必要时另提分区方案；
- v3兼容要求改变、新格式/配额需要迁移：先列影响范围请批准；
- 故障/恢复测试失败：候选不交付；不以正常读写通过抵消；
- GPU上下文容量或请求延迟退化：不能只报SSD吞吐提升；
- 重复失败无有效进展：如实报告，不继续白跑；
- 本方案原则是有目标、有量化停止条件；不是无限期重复修改。

## 20. 回退、保护与交接

当前阶段只是文档，不执行代码回退、构建或服务操作。

未来实施：
- 所有工作在新worktree/新build/新v4目录，保留当前分支和S1基线。
- 每阶段记录完整SHA、脏diff（包括untracked测试）、库hash、Python副本hash和启动命令。
- 回退先列文件/目录/PID/库/缓存格式/是否改历史；单独批准后操作。
- 推荐停候选实例，启动原已验证库+原目录，不自动git reset、不删除候选缓存。
- 旧程序不能写v4；不可把v4目录交给旧reader后要求它“自动迁移”。
- 失败夹具、日志和新格式缓存保留；删数据另行批准。
- 文档第一稿及后续修订保留普通Git提交，不重写历史。

交给下一位AI的提示词（可直接复制）：

~~~text
项目根 /mnt/nvme/LLM/0925。先完整读 fastllm/SSD_CACHE_REWRITE_PLAN.md；
它是方案，不是实施授权。用户需要的是后台写入持续达标、目标负载不丢点、
Capture不等后台、旧缓存兼容与完整恢复；不能以局部测试或0 skipped冒充修好。

核对当前HEAD、master、工作区未提交测试、so及Python实际加载路径。
root DATA_PROTECTION.md/LIMITS.md用户已确认从未建立，不重复追问。
读root EXPERIENCE.md的ERR；旧“最终通过”和tokens=4096结论见本方案更正。
明确 D1-overload 过载策略、D2-legacy 旧根挂载；未知不能自行默认。
当前新增阻断：Python `FORMAT_VERSION=3`、旧 `get_persistent_prefix_cache_version()` 单值 ABI、`Ensure` 的 v3 检查和 `DiskPrefixCache` 的 `/v3` 有副作用构造不能直接改成 v4。先按 §13.1 实现 capability bitmask + storage-config ABI；保留旧单值 ABI，仅 v3 单根兼容时 fallback。v4 writer 必须先预检再打开 `<prefix_cache_dir>/v4`，v3 只能经 `LegacyV3Reader` 显式只读挂载。

得到实施授权后按P0-P6做隔离核心重写；保留模型数学/旧目录和读语义。
先CPU故障/TDD，集中收敛实现，再冻结版本跑统一16K/32K矩阵；
不能中途改产品后复用旧通过报告。250K只有前置全通过后的最终一次。
阶段性Git与简体中文进度汇报必须做；失败有证据、无进展及时报告。
不动master/build-fastllm/origin；不在项目外写临时文件；只清理自己的PID。
如果派子代理，须另外有任务级批准并按文件归属划分，禁止A/C同时改存储核心。
交付包含源码/库hash、全样本时延、每个唯一checkpoint状态、独立审计、
旧/新strict恢复、多模态/DFlash、崩溃重建、资源清零、局限与回退路径。
~~~


## 23. ④ 跨检查点流水线 + 粗分块并行哈希（2026-09-29 设计稿，待实施）

**依据（全部实测，m7-pack / m6-move）**：linear+spec = 593ms，其中**打包仅 175**，**算摘要+暂存 417**（单线程 SHA256 ≈430MB/s）；
D2H 27 + store 225；转文字 210；落盘+fsync 228（不可动）。此前 4-worker 池化失败的原因是"每 8MiB 交接一次"。

**改法（按收益排序）**
1. **粗分块并行哈希**：给 HashPackPool 增加"一次任务算多个分块"的接口（`SubmitBatch`/`TakeOrderedBatch`），
   使一个区段（linear/spec/state）只发生 **1 次**交接而不是 15 次；分块大小与对象粒度解耦（对象仍是 8MiB，哈希在批内并行）。
   判据：`linear_store/spec_store` 的 417ms 显著下降，且对象指纹与串行一致。
2. **三段重叠（跨检查点）**：K 个 pinned 槽位，第 N 个检查点在"哈希+写盘"时，第 N+1 个的 D2H 已开始；
   必须保证：发布顺序仍由单 actor 串行、slot/credit 不提前复用（§6.1/§17.1）。
   判据：`total` 下降且"请求路径无后台等待"不变（Capture 仍不等待）。
3. **转文字与 I/O 重叠**：`metadata_encode` 210ms 放到与上一份写盘并行（需要流水线先落地）。

**判据与纪律**：每步改完必须 (a) 格式黄金字节/存储读写测试 PASS，(b) 一次采集、交错或相邻同配置对比，
(c) 只有实测更快才保留；(d) 未达标不得称解决（§17.3 可持续口径）。

> **【2026-10-02 校订标注 9｜§23 三步现状（逐条）】**
> **第 1 步（`SubmitBatch`/`TakeOrderedBatch` 粗分块并行哈希）：已实现，默认未启用。** 接口与实现见 `include/utils/disk_prefix_write_coordinator.h:211,217`、`src/utils/disk_prefix_write_coordinator.cpp:613,671`；模型侧接线见 `src/models/qwen3_5_persistent.inc:338-371`。默认关闭：`RequestedHashWorkers()`（同文件 `:274-281`）**无 env 时返回 0 = inline**，代码注释（`:269-273`）记载 A/B 实测池为**负收益**（inline 中位 1643 ms vs pool1 1755 / pool4 1713；超线 14/42 vs 25/42、19/42）。另有独立 A/B 记录“算摘要减半但总时长 +80 ms → 池保留为实验，默认 inline”（提交 `188c7365`，§23 标题稿的后续实测）。`PLAN-v3.md:17,68` 亦判定该方向“砍掉”，现存实现“需实测一次再定”。
> **第 2 步（跨检查点流水线：第 N 个在哈希+写盘时第 N+1 个 D2H 已开始）：未实现。** 当前 `D2Stream` 是每 lane 一份的就绪事件驱动的分段取回，不构成“检查点间三段重叠”。（与 §6.1 校订标注 3 一致。）
> **第 3 步（`metadata_encode` 210 ms 与上一份写盘重叠）：未实现。** 代码中 `metadata_encode_ms` 仍只是同一写路径内的计时项（`src/utils/disk_prefix_cache.cpp:5082`、`src/models/qwen3_5_persistent.inc:1908,1925`），没有与写盘并行的独立阶段。
> 依据：上述源码行；`PLAN-v3.md:17,68`；提交 `188c7365` 标题。

## 21. 本次方案落盘与自审验收

本轮获批动作是：深度调研、校订本方案、追加项目根 EXPERIENCE.md。逐项自审结果如下；本轮未执行 Git 提交。

| 自审项 | 结果 | 证据/边界 |
|---|---|---|
| 写入问题边界 | 通过 | 既有 S1/D1/D3 profile、U.2 O_DIRECT 和 CPU/I/O 数据；方案把计算、调度、提交、准入分开，未把 SSD 带宽当根因 |
| 5 项成本分解口径 | 通过 | §2.1 明确 StoreBytes 是实测、Append 约值是推算、子项不可与 export 段直接相加；旧“4096 增量达标”已撤销 |
| 外部项目调研 | 通过（研究范围明确） | §4 固定 vLLM/SGLang/Mooncake/CacheLib/RocksDB/TensorStore/TensorRT-LLM 提交与路径；未做外部项目在本机的吞吐竞跑，不把外部数字当 FastLLM 证据 |
| D2-stream 可执行性 | 通过（设计级） | §6.1 给出 K slot、CUDA event、hash pool、按序消费、HostLimit 账本和失败释放；实际收益仍须实施后测量 |
| Python/native v3/v4 接线 | 通过（设计级，前一版缺口已补） | §10.1.1/§13.1 固定旧单值 ABI 保留、新 capability/config ABI、writer_format、legacy_roots、identity scope、预检顺序和旧库降级规则；实际代码尚未实施 |
| 撕裂/恢复 | 通过（规格级） | §10.4 给出边界、CRC/digest、PREPARE/COMMIT、短尾、ERASE fail-closed、临时 catalog 原子替换；没有声称代码已通过故障测试 |
| 旧目录兼容 | 通过（规格级） | §12 锁定 v3 只读、v4 新根、显式 legacy_roots、不可原地升级和副本迁移；D2-legacy 挂载范围仍需用户拍板 |
| 写放大和 SQLite | 通过（审查级） | §4.1/§11.1 将 journal 设为恢复权威、SQLite 设为可重建投影，明确同步模式和 actor 新瓶颈风险 |
| 方案可交接 | 通过 | §15–§18 有文件归属、工作包、阶段 Git、CPU/TDD、16K/32K 矩阵、runner 合同、收尾及回退提示词 |
| 产品是否已修好 | 未通过/未宣称 | 当前没有实施重写、没有编译、没有启动服务、没有重写版 16K/32K 验收，也没有 250K |

> **【2026-10-02 校订标注 10｜§21 自审表的“尚未实施”已过时】**
> 第 4 行“重写尚未实施”与本表末行“当前没有实施重写、没有编译、没有启动服务……”**均已过时**：重写已实施并有提交——`feat/ssd-write-core-v4` 上包含 Route B（`3ff129a3`）、存储核心（`bea0dcc8`）、协调器/R1（`4a0b8aa5`、`3a3c9c0a`）、测试（`9439e455`）、审计与 runner（`44352e25`）等 2026-10-02 提交；S1 安全网批次见 `evidence/machine-accept-20261001/S1-ACCEPTANCE.md`。**但“产品是否已修好 = 未通过/未宣称”这一结论仍然成立**：§17.3 硬门槛当前均未达成（见校订标注 7），也没有 250K。依据：`git log`（只读）+ `S1-ACCEPTANCE.md` + `PLAN-v3.md:60`。

以下事项仍是实施前门槛，不能由接手 AI 自行默认：

1. §7 D1-overload：极端持续过载时选择显式漏点、延迟准入保证完整，还是批准额外资源层。
2. §12 D2-legacy：明确允许挂载哪些旧 v3 根；不允许扫描整个磁盘猜目录。
3. 取得针对产品重写/构建/服务/验收的单独授权后，按 P0–P6 在隔离 worktree/build/v4 目录执行。

调研/计划与产品状态分开：文档证明的是“下一位 AI 有可执行的设计、证据边界和验收合同”，不是“写盘问题已经修复”。本次补齐的是设计阻断，不是代码验收。 “从根本解决”的唯一出口仍是 §17 全部硬门槛在同一冻结产品上通过，250K 只能在前置门槛全部通过后执行一次。

## 22. 实测意外发现与计划修订（2026-09-29 追加）

本节只记录**已实测**的数据（v4 候选 worktree `/mnt/nvme/LLM/0925/fastllm-ssd-rewrite`），不是估算。
采集方式：`测试/ssd_write_acceptance.py --storage-version 4`，3 轮 ×（16K,32K），每轮 19 个检查点，共 54 个检查点差分。

**各次采集对应的库 sha256（取自各 run-dir 的 `manifest.json`，勿混用）**：

| tag | 库 sha256（前 16 位） |
|---|---|
| `diag-locate-1088` | `8f455c9ffd12e205` |
| `diag-actor-split` | `be1c2bf0f7362c66` |
| `diag-actor-inner` | `217285518dd309d3` |
| `diag-v4-cum`（更早，仅 14 节计数） | `84a949ad764743cb` |

### 22.1 单检查点实测（中位，ms）

| 项 | 值 |
|---|---|
| total_ms | 2183–2203 |
| 提交段 commit_ms | 1342–1355 |
| ├ actor_wait_ms（等提交线程） | 998–1002 |
| │ ├ actor_queue_ms（入队→出队） | **0.1** |
| │ └ actor_exec_ms（出队→完成） | **997** |
| │　 ├ 其中有计时的部分（写日志 114 + 同步 112 + 打包 16 + 索引 8 + 记录摘要 0.4） | **251** |
| │　 └ **无计时的部分** | **约 746** |
| metadata_encode_ms（状态正文序列化） | **214** |
| metadata_hash_ms | 5.9 |
| ref_walk_ms / precheck_scan_ms | 12.1 / 0.1 |
| D2H / 存储 / linear / spec | 24.5 / 223.8 / 378.3 / 214.7 |

### 22.2 与原计划假设的差异（意外发现）

1. **控制面瓶颈不在 queue，也不在 catalog，而在 actor 执行内部**。§11.1/§6（第 197、466 行）把候选瓶颈写成 "actor queue 或 catalog_apply_ms"，并假设 "actor 只验证引用并追加已准备对象和小型控制记录"。实测 `actor_queue_ms≈0.1`、`catalog_apply_ms≈8`，而 997 ms 的执行里**约 746 ms 没有任何计数**。该 746 ms 的成因**已于同日二次采集定位，见 §22.4**（结论：串行逐对象重算 SHA256 597 ms；不是排队、也不是被抢 CPU）。
2. **状态正文序列化（metadata_encode_ms≈214 ms）此前未被列为成本项**。§14 只要求为它计数，没有预期它占单检查点约 10%。
3. **提交控制面实测 1342 ms，远超 §17.3 建议余量 "commit 控制面 P95 ≤300 ms"**；即当前候选即使不看 ≤1.72 s 硬门槛，控制面本身也不达标。
4. **32K 场景每轮固定 3 次 `write_skipped`（reason=host_budget）**，16K 为 0 —— 与 §7.4 的 D1-overload 策略尚未拍板直接相关（仍需用户在 A/B/C 中选择）。
5. **疑似违反 §6 / 第 250 行**：`src/models/qwen3_5_persistent.inc` 的 `Ensure` 中，`targetStore` 与 `featuresStore` 是**同一 `directory` 上的两个 `DiskPrefixCache` 实例**（均为 `useV4=true`），按实现各自持有一个 actor 与一套 SQLite 连接；而计划要求 "目标/encoder 两个 cache namespace 共用同一 root 的 CommitActor"。**已于 2026-09-29 核实成立**（见 §22.4.3）；文本负载下 imageStore 无作业，不构成本次瓶颈，但多模态场景会让两个 actor 争同一 root 的锁与 SQLite。

### 22.3 据此修订的后续动作（P0–P6 顺序不变）

1. 按第 823 行 "先给计时证据"：把 actor 执行内部拆为 **取锁 / 对象装配与内存拷贝 / SQLite 行写入**，并回报**线程 CPU 时间 vs 墙钟**（CPU 远小于墙钟即"被抢 CPU"，而不是算法慢）。
2. 核实并处理 §22.2 第 5 条（同 root 双 actor）：先核实，再按第 197/250 行决定是否合并为单 actor；**禁止无证据增加 writer**。
3. `metadata_encode_ms` 列为优化候选，但必须**先定位后改**，不得先改后量。
4. 以上收敛后才重做 P4 冻结 → 跑满 §17.2 七行矩阵 → P6 交付。
5. 未解决前不得在任何汇报中把本候选称为"已达标"。

### 22.4 二次采集：746 ms 已定位（2026-09-29）

采集：`--tag diag-actor-inner`，3 轮 ×（16K,32K），54 个检查点差分，库 sha256 `217285518dd309d346c9778d4c39e128a9945c60d24b46548246f8dc932103de`。

#### 22.4.1 单检查点中位（ms）

| 项 | 值 | 说明 |
|---|---|---|
| total_ms | **2185.0** | 硬门槛 1720 |
| 提交段 commit_ms | 1349.8 | |
| └ actor_exec_ms | **1006.8** | 排队仅 0.1（actor_queue_ms） |
| 　├ **object_verify_ms** | **597.3** | **提交路径逐对象重算 SHA256 —— 元凶** |
| 　├ object_write_ms | 405.0 | 其中含写盘 114.7 + 同步 112.5 + 打包 16.6，余约 161 为装配/拷贝 |
| 　└ commit_lock_ms / ref_walk_ms / precheck_scan_ms | 0.2 / 11.6 / 0.1 | 全部可忽略 |
| metadata_encode_ms | 216.2 | 状态正文序列化 |
| metadata_hash_ms | 6.0 | |
| **actor_cpu_ms（线程 CPU）** | **946.2** | 与墙钟 1006.8 仅差 60.6 → **不是被抢 CPU** |
| D2H / 存储 / linear / spec | 24.9 / 224.0 / 376.7 / 217.5 | |

#### 22.4.2 结论与门槛算术（已实算）

- 597.3 ms 占提交段 **44.3%**、占总耗时 **27.3%**，是**串行**在 actor 线程上执行的重复摘要；计划 §10.4 第 2 条只要求**重建时**逐对象重算，写侧复核是 v4 实现自行加入的。
- 需削减 465.0 ms；**仅移除该串行重复校验：2185.0 − 597.3 = 1587.7 ms → 落入 1.72 s 门槛内**（再削减装配拷贝约 80 ms 可到约 1507 ms）。
- **边界**：以上是"若该串行复核被移出关键路径"的算术推论，**不等于已达标**；须实现并重新采集验证后才可声明。

#### 22.4.3 已核实的合同偏离（§6 / 第 250 行）

`src/models/qwen3_5_persistent.inc` 第 418–421 行：`targetStore` 与 `featuresStore` 用**同一 `directory`**、同一 `useV4` 构造；`src/utils/disk_prefix_cache.cpp` 第 450–455 行显示每个 `DiskPrefixCache` 在 v4 模式**各自** `DiskPrefixV4Store::Open(directory,…)`，因此**各自持有一个 actor、一套 SQLite 连接与各自的 flock**。计划第 250 行要求"目标/encoder 两个 cache namespace 共用同一 root 的 CommitActor"。**文本负载下 imageStore 无作业（第 737/974 行仅多模态使用）→ 不是本次 2185 ms 的成因**，但属合同偏离。

#### 22.4.4 待用户拍板的两种改法（不得由执行 AI 自选）

- **甲（计划方向一致）**：把逐对象复核放到固定哈希池**并行**执行，同时完成 §6.1 的 D2H/hash 真机接线；校验能力不减，串行段移出 actor。对应第 823 行"必要时另提分区方案"。
- **乙（先止血、最小改动）**：写侧复核改为**默认关闭**、`FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1` 可开，与 S1 对 `IndexPacked` 二次哈希的既有处理一致（读回与重建仍逐对象 SHA256）。

两案都必须遵守 §0 第 4 条"不因优化降低数据损坏/撕裂/兼容的校验能力"，且**实现后必须重新采集验证，未验证前不得声明达标**。

> **【2026-10-02 校订标注 11｜§22 的后续落地（双 actor 已修、写侧复核默认开、台账不覆盖 Route B）、§22.4.4 两案的执行结果】**
> 1. **§22.4.3 双 actor**：已由 `DiskPrefixV4Store::OpenShared` 修复——同一 canonical 目录的 v4 store 经共享注册表复用同一实例（`src/utils/disk_prefix_cache.cpp:674` 调用、`:3677` 实现；`include/utils/disk_prefix_cache.h:182` 声明），因此 target/encoder 不再各自持有 actor/SQLite/flock。
> 2. **§22.4.4 甲**：其中“把逐对象复核放到哈希池并行”在代码中存在（`StoreHashed` 走池 + `SubmitBatch`），但**默认未启用**（与 §23 校订标注 9 同一开关）；“§6.1 D2H/hash 真机接线”部分已随 R1 每 lane 一套 D2Stream 落地。
> 3. **§22.4.4 乙**：已实现且**默认开启**——`StrictWriteVerifyEnabled()` 无 env 时返回 `true`（`src/utils/disk_prefix_cache.cpp:83-87`；写侧复算已并行化，“能力不减、串行段摊开”）。用户 2026-10-02 拍板“**保持默认开**”（`PLAN-v3.md:36`）。注意与读路径 `StrictVerifyEnabled()`（默认关）是**两个不同开关**（同文件 `:72-78` 注明）。
> 4. **§22.5 台账**：表中四次采集均为 **2026-09-29**、早于 Route B（Route B 提交 `3ff129a3` 为 2026-10-02）。⇒ 该台账的 `total/commit/actor_exec/object_verify/metadata_encode` 等数值**不覆盖 Route B**，不能用于评价块链布局后的写路径。
> 依据：上述源码行；`PLAN-v3.md:36`；`git log` 提交日期。

### 22.5 采集台账（原始数据位置 + 各次中位）

四次 GPU 采集的**原始日志与产物**（均在项目内、**未纳入 git**，因为 build 目录被忽略）：

| tag | 目录 | 轮次/样本 | 磁盘 | 库 sha256（前 16 位） |
|---|---|---|---|---|
| `diag-v4-cum` | `fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-v4-cum/` | 3 轮 × 19 = 54 | 11 GB | `84a949ad764743cb` |
| `diag-locate-1088` | 同目录 `/diag-locate-1088/` | 54 | 11 GB | `8f455c9ffd12e205` |
| `diag-actor-split` | 同目录 `/diag-actor-split/` | 54 | 11 GB | `be1c2bf0f7362c66` |
| `diag-actor-inner` | 同目录 `/diag-actor-inner/` | 54 | 11 GB | `217285518dd309d3` |

每个 tag 下含：`manifest.json`（库路径+sha256+参数）、`summary.json`（runner 汇总）、`round-N/{server.log, command.json, cache/}`；
诊断行在 `round-N/server.log` 里的 `[Prefix SSD] v4-store-cum: …`（累计值，逐检查点差分即得下表）。

**各次单检查点中位（ms，按出现顺序）**

| tag | total | commit | actor_wait | actor_queue | actor_exec | actor_cpu | object_verify | object_write | metadata_encode |
|---|---|---|---|---|---|---|---|---|---|
| diag-v4-cum | 2186.3 | 1341.4 | 未采集 | 未采集 | 未采集 | 未采集 | 未采集 | 未采集 | 未采集 |
| diag-locate-1088 | 2183.1 | 1354.5 | 1002.0 | 未采集 | 未采集 | 未采集 | 未采集 | 未采集 | 213.9 |
| diag-actor-split | 2202.5 | 1342.4 | 997.6 | **0.1** | 997.5 | 未采集 | 未采集 | 未采集 | 214.1 |
| diag-actor-inner | 2185.0 | 1349.8 | 1006.9 | **0.1** | 1006.8 | **946.2** | **597.3** | 405.0 | 216.2 |

（另：`diag-v4-cum`/`diag-locate-1088` 的 D2H/存储/linear/spec 分段中位分别为 25.6/224.8/378.4/218.4 与 24.5/223.8/378.3/214.7。）

**2026-09-29 追加批次（同机、同库或已注明）**：

| tag | 用途 | 结论 |
|---|---|---|
| `ab-inline-r1..r3` / `ab-pool1-r1..r3` / `ab-pool4-r1..r3` | 哈希池单变量 A/B（交错 3 轮、每组 63 样本、含 mpstat/pidstat） | **inline 最快**：中位 1643 vs pool1 1754 / pool4 1723；超线 21/63 vs 36/63、32/63 → 默认改回 inline（提交 `55d3747a`） |
| `pack-serial4`（2 轮，被中止） | 打包并行首版对照 | 无有效结论（用户要求缩短，改用 1 轮） |
| `pack2-serial` / `pack2-parallel` | 打包并行（各 1 轮 21 样本） | **正确性确定**：`object_fingerprint` 两侧完全相同（`5df8ab3d…`）、审计 1/1；**性能 −50ms（−3%）幅度待复验**（提交 `20ce536f`） |
| `m-interval4096`（已中止，并入 full 批次） | 真 interval4096 | 由 `full-interval4096` 取代 |
| `full-*`（9 行一次性批次） | 计划 §17.2 全场景一次采齐 | 见 `full-chain.log` 与 `evidence/INDEX.md` |
| `gap2-*` / `gap3-*`（补跑） | 补齐 full 批次失败/缺失的行 | 长输出 271 token + 接受率 45.31%/46.09%；三路相同前缀第 2/3 路 **cached=30720**（1.8 s / 13.0 s）；三路不同前缀 3×14 committed；v3+strict 6/1。**自造 bug 两次已记 ERR**（库路径带 `..`、同前缀断言/长生成提示词） |

复核方式：对任一 tag，取其 `round-*/server.log` 的 `v4-store-cum` 行做**相邻差分**再取中位；`export-profile` 行给分段。差分脚本不得写 `/tmp`（本人已因此第 4 次违规并记录在 `EXPERIENCE.md`）。

## 24. 2026-10-02 现状补注（追加节）

> 本节是**追加的现状说明**，不改动前文；它汇总当前已批准的技术路线与验收拍板结论，出处为 `evidence/machine-accept-20261001/PLAN-v3.md`（2026-10-02，用户已批准）。

### 24.1 三项已批准的主线技术路线 + 一项条件项

按 `PLAN-v3.md` 的批次划分（`:41-55`）与拍板（`:33-39`）：

| 代号 | 内容 | 批次/状态 | 出处 |
|---|---|---|---|
| **R1 并发写** | 写路径并发化（单 worker → N lane；只并行“模型侧的 D2H/哈希/打包/组批”，**不增加 store writer**，控制面仍单 actor） | W1 写核心 | `PLAN-v3.md:9,44,72`；实现见 `src/models/qwen3_5_persistent.inc:283-310`（默认 4 lane，上限 16） |
| **R2 排队不丢** | 过载时“推迟”而非丢弃（`Submit` 排队化 + `max_submit_defers=32`，去掉 `queue.size()>=16` 硬上限） | W4 准入批 | `PLAN-v3.md:10,34,48` |
| **R3 淘汰旧对象** | 预算满时优先淘汰**最旧且未被引用**的缓存对象（LMCache/Mooncake 式），不再“无受害者丢最新” | W4 准入批 | `PLAN-v3.md:34,48`；`PLAN-v3.md:27` 业界依据 |
| **R7 延迟水位** | 水位改用**延迟比率**（vLLM 式 `LOCAL_HIGH_WATER_S`），替代固定字节水位 | W4 准入批 | `PLAN-v3.md:28,48` |
| **R4 状态增量（条件项）** | 状态增量写，但必须配“每 8 个检查点一个全量自愈点”＋故障注入验证；**先量 R1 是否已够 μ≥λ/1.2，不够才做** | W6 条件批 | `PLAN-v3.md:35,50` |

补充：§7.4 的过载策略（D1 决策门）已拍板为 **B′**——“SGLang 式推迟 ＋ LMCache 式淘汰最旧未被引用对象，**不丢新检查点、不无界推迟**”（`PLAN-v3.md:34`）；`STRICT_WRITE_VERIFY` 保持默认开（`:36`）；v3 旧根明确“**不管**”，从 §17.2⑥ 与 §12 硬门槛移除（`:37`）。

### 24.2 验收负载回正（拍板结论）

**`host_limit=2048`（MiB）、GPU pin 用默认值**（`min(256 MiB, 池/10)`）。r9 真机曾把 GPU pin 抬到 2048 MiB，须回正；固定参数写入 runner。出处：`PLAN-v3.md:39`（拍板第 6 项）。相关代码：`src/models/qwen3_5_persistent.inc:641-644`（`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB` 未设或不设 = 0 时为旧默认 `min(256MiB, 池/10)`）。

### 24.3 验收硬门槛（`PLAN-v3.md:57-65`）

1. **零丢点**：`skipped/degraded/failed=0`（`queue_limit`、`ssd_d2_submit`、`host_budget_*` 全为 0）；
2. **可持续**：μ ≤ λ/1.2，尾部 max 不超线，队列无持续正斜率，报告高水位；
3. **重启命中 ≥99%**（当前 56% = 143,360/256,026）；
4. 输出逐字节一致（H vs M，`temperature=0`，sha256 全等；**当前 v4/Route B 版本尚未跑过**）；
5. 恢复字节一致；
6. 独立审计通过（**已适配块链 root**，见 §17.4 校订标注 8）；
7. `FASTLLM_PREFIX_CACHE_SELFCHECK`：`unrestorable=0`；
8. 资源清零。

### 24.4 与本文其他校订标注的关系

- Route B 块链取代 manifest-tree：见 **§9 校订标注 4**、**§10.1 校订标注 5**、**§11.3 校订标注 6**；
- 过时状态与完成度：见 **§21 校订标注 10**、**§17.3 校订标注 7**；
- 并行哈希默认关闭、跨检查点流水线与 metadata_encode 重叠未实现：见 **§23 校订标注 9**；
- packed-log-2 不属本基线：见 **§5.1 校订标注 2**；
- §22 后续落地（双 actor 已修 / 写侧复核默认开 / 台账不覆盖 Route B）：见 **§22 校订标注 11**；
- §1.1 标签哈希更正：见 **校订标注 1**。
