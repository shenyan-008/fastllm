# FastLLM SSD 持久前缀缓存：写入调度核心与提交索引核心重写方案

版本：2026-09-28
目标分支：feat/ssd-prefix-cache
当前研究基线：HEAD 73605a5d2c1737d39c6efd4ad82161e35e63c351
master：9cc7d06953dbe8ba9a2438e3cceb3c5897253d47
保护边界：不动 master、build-fastllm、origin、模型权重和已有旧缓存目录。
验收限制：中间只用 16K/32K；250K 只能在所有前置验收完成后执行一次。

## 1. 决策

不重写整个 SSD 缓存系统。重写两个结构性核心：

1. 写入调度核心：快照捕获、GPU 页面生命周期、D2H、队列、并发、同 key 合并、背压和完成通知。
2. 提交索引核心：对象批量提交、manifest 发布、SQLite 索引更新、锁隔离、恢复和 RebuildIndex。

保留：

- 旧 packed-log-1 和 packed-log-2 读路径；
- 对象 SHA256 读取校验；
- 容器文件和 CRC/header 校验；
- 多模态首轮、中轮、尾轮语义；
- linear attention 状态；
- DFlash/MTP speculative 状态；
- Python identity、CLI 参数和 restore 接口；
- 现有旧缓存目录。

新写入使用独立 v4 写目录。旧目录只读兼容，不覆盖、不原地迁移。

## 2. 已查证的根因

### 2.1 SSD 不是物理带宽瓶颈

已有 S1 实测：

- 单检查点有效数据约 179.75 MiB；
- worker CPU 使用率 90–96%，等待接近 0；
- U.2 顺序写约 2.5 GB/s；
- 写入期磁盘利用率约 1.9–3.7%。

结论：时间主要花在 CPU 摘要、元数据和索引提交，SSD 没有写满。

### 2.2 当前版本的真实性能证据

对 66 个 checkpoint profile 的统计：

- S1 基线：total 中位 2211.7 ms，66/66 超过 1.72 s；
- b7972e29 候选：total 中位 1818.55 ms，48/66 超过 1.72 s；
- D3 packed-log-2 候选：total 中位 1225.5 ms，5/66 超过 1.72 s；
- D3 首个 2048-token checkpoint 中位约 987.65 ms；
- D3 30720-token checkpoint 中位约 1796.3 ms。

D3 已经证明缩小记录摘要范围和紧凑 JSON 序列化有效，但长上下文尾部仍有提交控制面长尾，所以 D3 不是最终架构。

### 2.3 重复摘要和元数据序列化

旧路径对约 180 MiB packed record 做完整 SHA256。D3 新格式使用对象清单摘要，保留对象 SHA256、CRC、结构覆盖和 strict 读校验。

当前仍存在的提交路径：

WriteSession::Commit
→ State::Flush
→ Append
→ IndexRecord/IndexPacked
→ Publish
→ ApplyEvent
→ SQLite transaction

关键位置：

- src/utils/disk_prefix_cache.cpp:1496：Flush；
- :1535：WriteSession::Commit；
- :844：Publish；
- :797：ApplyEvent。

### 2.4 请求侧和后台队列耦合

当前 Capture 在队列满时执行 changed.wait(lock)，位置：

src/models/qwen3_5_persistent.inc:864–870

队列受以下限制：

- queue size；
- checkpointJobs；
- HostLimit；
- GPU pinned page budget。

旧版本达到上限时直接 write_skipped；后续改成等待后，丢点减少，但请求线程可能被拖住。这个改动不是“后台完全不影响请求”的最终解法。

### 2.5 当前正确性缺口

新增存储层回归曾实际失败：

database table is locked code=6

因此在重写前必须先把 SQLite writer 的所有权和恢复测试定义清楚，不能继续通过增加忙等掩盖锁竞争。

## 3. 外部项目调研

### 3.1 vLLM FlexKV

本地参考：

vllm/vllm/distributed/kv_transfer/kv_connector/v1/flexkv_connector.py:238–253

语义：

- request_finished 声明异步保存；
- 保存未完成前，相关 block 不释放；
- get_finished 返回已完成请求。

可借鉴：保存任务生命周期、完成通知、block 所有权转移。

不能直接照搬：FlexKV 不负责 FastLLM durable checkpoint、对象 SHA256、packed manifest、linear/spec 状态和旧目录恢复。

### 3.2 vLLM LMCache connector

本地参考：

vllm/vllm/distributed/kv_transfer/kv_connector/v1/lmcache_connector.py:147–206

语义：

- start_load_kv 后异步加载；
- layer-wise save；
- wait_for_save 是生命周期边界；
- get_finished 返回异步完成任务。

可借鉴：分层异步保存和明确完成信号。

### 3.3 vLLM backpressure

本地参考：

vllm/vllm/v1/kv_offload/tiering/backpressure.py:9–103

它把压力检测、是否保存、丢弃统计和恢复策略分开。FastLLM 不采用静默丢弃，但应采用同样的显式 pressure metrics 和 degraded 状态。

### 3.4 LMCache filesystem connector

本地参考：

fastllm/third_party/lmcache_fs/fs/connector.cpp:75–101,165–213

它使用 worker pool、临时文件、写完后 atomic rename、失败时清理临时文件。

可借鉴：

- 临时结果与最终可见对象分离；
- 完成后原子发布；
- 失败不留下半成品。

### 3.5 当前 FastLLM 已有资产

当前 include/utils/disk_prefix_cache.h 已明确设计为：

- append-only、offset-addressed container；
- SQLite 是可重建 catalog；
- ReadSession 和 RebuildIndex 是稳定接口。

因此不需要把整个读系统推倒，只需替换写端和索引提交端。

## 4. 目标架构

### 4.1 三阶段流水线

请求线程：

- 只创建 immutable SnapshotTicket；
- 不打开 SQLite；
- 不执行完整 metadata 序列化；
- 不等待 commit；
- 只在明确的资源降级策略下返回状态。

D2H/hash workers：

- 等待 CUDA event；
- D2H 到 K 个 pinned host slots；
- D2H 完成后立即释放 GPU page；
- 对 object chunk 做 SHA256；
- 构造 PreparedObject 和 PreparedManifest。

CommitCoordinator：

- 单独提交线程；
- 唯一 SQLite writer connection；
- 批量追加日志；
- 批量更新索引；
- 发布 COMMITTED 或 FAILED。

### 4.2 SnapshotTicket 状态机

建议字段：

- sequence；
- checkpoint key；
- request/state 标识；
- snapshot；
- page leases；
- estimated bytes；
- completion；
- parent checkpoint；
- status。

状态只允许单向：

ADMITTED
→ GPU_COPY_PENDING
→ HOST_READY
→ HASHING
→ MANIFEST_READY
→ COMMIT_PENDING
→ COMMITTED

失败状态：

FAILED 或 CANCELLED

每次状态变化都必须通知等待方并更新 metrics。

### 4.3 同请求 FIFO 和跨请求并行

每个 ExportState 维护：

- nextIssue；
- nextCommit；
- pendingBySequence。

规则：

- 同一请求严格按 sequence 提交；
- 不同请求可并行 D2H/hash；
- worker 不再使用大 exportMutex 串住整个 Export；
- 某个 sequence 失败，后续任务得到明确 failed-parent 状态；
- 不允许无序发布 checkpoint。

### 4.4 同 key 合并

全局维护 inFlight[key]：

- 第一个任务成为 owner；
- 后续任务成为 waiter；
- owner 成功后 waiter 直接复用 manifest；
- owner 失败后 waiter 重新竞争；
- 已存在 key 在 GPU D2H 之前做轻量索引检查；
- 禁止先读回一整份 checkpoint 再发现 already_present。

## 5. 有限资源和背压策略

有限 GPU/主机内存下，以下三项不能同时无限保证：

1. 任意过载时请求永不等待；
2. 任意过载时永不丢；
3. 内存固定有界。

本方案承诺：

- 验收负载内：请求不等待后台提交，write_skipped 为 0；
- 超出容量：返回 cache_degraded，记录原因和计数；
- 不允许静默丢弃；
- 不把 wait 伪装成异步成功。

初始内部参数：

- K=4 D2H slots/rank；
- K=4 hash workers；
- 每 slot 最大 8 MiB；
- 总 host staging 受 HostLimit；
- 参数进入日志和 statistics，不增加用户 CLI。

如果产品要求任意过载下同时“零等待、零丢失、固定内存”，必须在三者中放宽一项；这不是实现技巧能消除的物理约束。

## 6. 新写入格式

### 6.1 版本

旧：

- root/v3；
- packed-log-1/2；
- 只读。

新：

- root/v4；
- packed-log-3；
- 新写入和新索引。

旧目录不迁移、不覆盖。

### 6.2 日志记录

OBJECT_BATCH：

- object count；
- hash/bytes table；
- object payloads；
- object batch digest。

MANIFEST_PREPARE：

- identity；
- family；
- checkpoint key；
- token length；
- parent checkpoint；
- 新增 object refs；
- linear/spec refs；
- manifest digest。

MANIFEST_COMMIT：

- prepare offset；
- checkpoint key；
- commit digest；
- publication sequence。

只有 OBJECT_BATCH、MANIFEST_PREPARE 和 MANIFEST_COMMIT 都同步成功，checkpoint 才可见。

### 6.3 长上下文增量 manifest

不再在每个 checkpoint 重写完整累计 KV 清单：

- checkpoint 2048 写入新增 bundle；
- 后续 checkpoint 只写新增 refs 和 parent；
- linear/spec 使用 chunk-level refs；
- reader 沿 parent chain 合并；
- parent chain 到固定深度后后台 flatten；
- flatten 不阻塞请求。

## 7. 提交索引核心

### 7.1 单一提交者

新增 CommitCoordinator：

- 一个 SQLite writer connection；
- 预编译 objects/checkpoints/refs statements；
- 一批 checkpoint 一个事务；
- worker 不直接操作 catalog；
- maintenance 不与 commit 抢同一写锁；
- reader 使用只读连接。

### 7.2 批量 refs

禁止逐 ref prepare/bind/step/finalize。

采用：

- session staging table；
- 一次批量 object existence 校验；
- 一次 INSERT SELECT 更新 refs；
- 一次 checkpoint update；
- 一次事务提交。

SQLite busy 必须分类：

- writer 内部错误：失败；
- maintenance 竞争：延迟 maintenance；
- reader 竞争：不影响 writer。

不能依赖 busy_timeout 掩盖设计错误。

## 8. 恢复与 RebuildIndex

恢复顺序：

1. container header；
2. record header magic/CRC/physical；
3. OBJECT_BATCH 清单和对象长度；
4. object SHA256（strict 或 recovery policy）；
5. MANIFEST_PREPARE digest；
6. MANIFEST_COMMIT 指向 prepare；
7. 发布 checkpoint；
8. 重建 SQLite 索引。

以下情况不发布当前 checkpoint：

- header 撕裂；
- object batch 不完整；
- prepare 没有 commit；
- manifest digest 不匹配；
- 引用对象缺失；
- 对象长度冲突。

其他 checkpoint 不受影响。

新增 failpoint：

- after_object_sync；
- after_prepare_sync；
- after_commit_sync；
- before_index_publish；
- after_index_publish；
- before_rebuild_swap。

## 9. 代码范围

主要修改：

- src/models/qwen3_5_persistent.inc
- include/utils/disk_prefix_cache.h
- src/utils/disk_prefix_cache.cpp
- test/basic/test_disk_prefix_cache.cpp
- test/api/test_persistent_cache_drain.py
- tools/fastllm_pytools/llm.py
- tools/fastllm_pytools/server.py

不修改：

- master；
- build-fastllm；
- origin；
- 模型权重；
- CUDA 推理算子；
- 旧缓存目录。

## 10. 其他 AI 的执行包

### Agent A：存储格式和恢复

范围：

- disk_prefix_cache.cpp/h；
- test_disk_prefix_cache.cpp。

顺序：

1. 先写 v4 crash/rebuild tests；
2. 实现 v4 scanner；
3. 实现 v3 reader；
4. 实现 prepare/commit marker；
5. 运行 storage unit tests；
6. 不改模型代码。

完成标准：

- v3 可读；
- v4 可写可读；
- torn object 不发布；
- torn manifest 不发布；
- 删除 SQLite 后 RebuildIndex 恢复；
- database table is locked 为 0。

### Agent B：写入调度

范围：

- qwen3_5_persistent.inc；
- qwen3_5.cpp 现有 Capture 接线。

顺序：

1. SnapshotTicket；
2. K-slot D2H；
3. D2H 后立即释放 GPU pages；
4. 同请求 FIFO；
5. 同 key merge；
6. Capture 不直接等待 SQLite；
7. metrics。

完成标准：

- Capture 不打开数据库；
- 目标负载 capture_blocked_ms 为 0；
- same request FIFO；
- 45 checkpoint 并发全提交。

### Agent C：提交索引

范围：

- ApplyEvent；
- Publish；
- WriteSession::Commit；
- CommitCoordinator。

顺序：

1. 单 writer connection；
2. prepared statements；
3. staging refs；
4. batch commit；
5. 锁竞争分类；
6. commit metrics。

完成标准：

- database table is locked 为 0；
- 32K 尾部 commit 低于 500 ms；
- RebuildIndex 与在线索引一致。

### Agent D：验收

顺序：

1. storage unit；
2. 16K/32K 三轮；
3. old v3 strict；
4. new v4 strict；
5. 多模态首/中/尾；
6. 三路不同前缀；
7. 三路同 key；
8. crash/rebuild；
9. 资源收尾；
10. 最后一次 250K。

## 11. 一次性执行顺序

P0：冻结当前 HEAD、库哈希、工作区和回退路径。

P1：提交 storage tests。

P2：实现 v4 writer/recovery。

P3：实现 SnapshotTicket/CaptureCoordinator。

P4：实现 CommitCoordinator。

P5：一次编译 fastllm_tools。

P6：运行 storage unit tests。

P7：运行统一 16K/32K 矩阵。

P8：strict、旧 v3 兼容、新 v4 读写。

P9：独立审计、crash/rebuild、资源收尾。

P10：仅全部通过后执行一次 250K。

任一阶段失败：

- 停止；
- 保存日志；
- 报告失败原因；
- 不自动回退；
- 不删除缓存；
- 回退必须指定完整提交哈希并另行批准。

## 12. 验收门槛

正确性：

- 16K 三轮：所有 checkpoint committed；
- 32K 三轮：所有 checkpoint committed；
- 三路不同前缀：expected=45、write_skipped=0；
- 三路同 key：一次真实导出，其余复用；
- strict restore 通过；
- 多模态首/中/尾命中；
- DFlash 状态存在；
- linear state 完整；
- audit 对象/记录/refs 全通过；
- crash/rebuild 全通过；
- database table is locked 为 0。

调度：

- Capture 不等待 SQLite；
- capture_blocked_ms=0；
- 目标负载中不出现 queue wait；
- 同请求 FIFO；
- shutdown drain complete。

性能：

- 2048 checkpoint ≤ 1720 ms；
- 4096 checkpoint 按实际增量定义达标线；
- 32K 尾部 checkpoint 不持续超线；
- 并发队列不持续增长；
- commit_wait_ms 不随上下文线性失控。

资源：

- ftllm=0；
- 8080 无监听；
- 10 卡显存=0；
- 无后台 worker 残留；
- 中间产物只在项目目录。

## 13. 风险、代价和收益

风险：

- GPU page 生命周期：高；
- recovery/commit marker：高；
- SQLite 批量提交：中高；
- 旧目录兼容：中；
- 长上下文 parent chain：中；
- 资源边界策略：中。

代价：

- 新写入状态机；
- 新 v4 写入格式；
- v3/v4 双读；
- storage crash/lock/rebuild 测试；
- 重新跑完整 16K/32K；
- 250K 只能最后一次。

收益（推算，不是保证）：

- 去掉整条 record SHA256 的收益已实测；
- 紧凑 metadata 的收益已实测；
- 增量 manifest 将消除随上下文增长的重复状态序列化；
- 单 writer + batch refs 将消除逐对象 SQLite 提交和锁竞争；
- 目标是 2048/4096 checkpoint 小于 1.72 秒，32K 尾部不再持续增长；
- 目标负载下请求不等待后台提交且 write_skipped 为 0。

## 14. 当前调研和落盘状态

本文件是给其他 AI 直接执行的规格，不是代码提交的替代品。

研究证据来源：

- FastLLM 当前源码和日志；
- EXPERIENCE.md 的 ERR/EXP；
- vLLM FlexKV；
- vLLM LMCache connector；
- vLLM offload backpressure；
- 本地 LMCache filesystem connector；
- FlexKV SSD transfer。

当前已知限制：

- 当前工作区存在未提交的 test/basic/test_disk_prefix_cache.cpp 回归测试改动；
- 最新 storage 回归曾出现 database table is locked；
- 250K 未执行；
- 本方案本身不改产品代码。

## 15. 当前 database table is locked 回归的已验证解释

当前代码的 Scan/Recover 会遍历一个 SQLite Statement 游标，然后 replay lambda 在同一个 Database 上创建、写入并删除临时 commit_refs 表。独立 Python 复现证明：一个仍然打开的 SELECT cursor 存在时，DROP 临时表会返回 SQLITE_BUSY/SQLITE_LOCKED；关闭 cursor 后 DROP 才成功。

因此，当前锁错误不能靠增大 busy_timeout 解决。v4 CommitCoordinator 必须满足：

1. 先把待 replay 的 event rows 物化到 C++ vector，再关闭 SELECT Statement；
2. 一个 commit batch 内不创建/删除与活动 cursor 关联的临时表；
3. 所有 writer 操作由唯一 writer connection 顺序执行；
4. 每个事务结束前关闭本批所有 Statement；
5. 对 SQLITE_BUSY、SQLITE_LOCKED 分别记录持锁阶段和 batch id，并让单元测试复现后归零。

这项解释是已验证事实，不是推算。修复它是重写提交核心的必要入口。

