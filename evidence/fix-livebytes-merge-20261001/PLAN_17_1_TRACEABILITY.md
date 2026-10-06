# 计划 §17.1「逐条要求 → 证据」对照表

生成：2026-10-01。依据：`evidence/docs/SSD_CACHE_REWRITE_PLAN.md` §17.1（第 645–677 行）逐条抄录，
对照现有 CPU 测试套件的用例名与已归档的故障注入结果。

**边界（必读）**：本表是**按测试名与用例声明的覆盖范围做的对应**，本轮**没有**为每条要求重跑一次；
凡标"未确认"的，表示现有证据不足以判定，**必须补测或补证据后才能声明覆盖**。
标"未覆盖"的表示确认没有对应用例。**任何一项标未确认/未覆盖，都不得在对外结论里说"§17.1 全覆盖"。**

测试套件与用例：

| 套件 | 文件 | 用例 |
| --- | --- | --- |
| `disk_prefix_store_test` | `test/basic/test_disk_prefix_store_v4.cpp` | 31 个（见下） |
| `disk_prefix_hostlimit_test` | `test/basic/test_disk_prefix_hostlimit.cpp` | `hostPipelineDepthTwoNoDeadlock`、`budgetFloorStillHasCompletionWindow`、`hardRejectIsVisibleNeverFakeSuccess`、`pipelineReportsPriorFailureAtAdmission` |
| `disk_prefix_format_test` | `test/basic/test_disk_prefix_format_v4.cpp` | `headerLayout`、`objectTableRules`、`manifestNodeRules`、`digestDomains`、`objectBatchPayload`、`journalRecordCodecs`、`controlLogCrashClassification`、`manifestTree`、`controlLogGoldenFile` |
| `disk_prefix_storage_test` / `disk_prefix_coordinator_contract_test` | `test/basic/test_disk_prefix_storage.cpp`、`test_disk_prefix_coordinator_contract.cpp` | 配置/合同用例 |
| 故障注入归档 | `evidence/closeout-faults-20260930/` | 短写 96/96、系统调用 74/74、第二实例 |

## A. 格式与兼容

| # | 计划要求 | 状态 | 证据 / 缺口 |
| --- | --- | --- | --- |
| A1 | v3 log-1、log-2、v4 黄金记录读取；未知格式拒绝且原文件不变 | **已覆盖** | `controlLogGoldenFile`、`journalRecordCodecs`（v4 黄金）；`legacyV3ReaderReadsAndVerifies`（v3 只读）；`corruptLogFailsClosed`、`controlLogCrashClassification`（拒绝且不改原文件） |
| A2 | chunk 必须 array；整型/长度溢出、table bounds、coverage、坏 hash/CRC、环/越界 tree | **部分** | `objectTableRules`、`objectBatchPayload`、`manifestNodeRules`、`manifestTree`、`headerLayout` 覆盖溢出/bounds/表规则/树；"chunk 必须 array"这一条**未确认** |
| A3 | hash 输入生命周期；强制线程交错，在 future 完成前不得 move/reuse | **未确认** | `storeVerifiedUsesHashPool`（池化提交）与 `secondCheckpointSharesFirstChunk` 只覆盖共享 chunk 的正确性；没有强制交错的用例 |
| A4 | 旧/新同语义返回规范化 state 相同；raw tokens 不落盘 | **部分** | `v4RejectsInvalidState`（raw tokens / 非法摘要必须拒绝）已覆盖后半句；"旧/新同语义规范化相同"**未确认** |

## B. 持久性

| # | 计划要求 | 状态 | 证据 / 缺口 |
| --- | --- | --- | --- |
| B1 | payload 字节损坏但清单 digest 正确：默认 rebuild 也必须排除相关 checkpoint | **已覆盖** | `rebuildRejectsCorruptPayload` |
| B2 | payload/header/prepare/commit 各边界截断 | **部分** | `unfinishedTailPublishesNothing`、`missingCommitIsNotPublished`、`v4FailpointsRecoverWithoutPhantoms` 覆盖尾部/COMMIT；header、PREPARE 的**精确边界截断未确认** |
| B3 | 每个 failpoint 退出后恢复；COMMIT synced 但 SQL 未完成可幂等重放 | **部分** | `v4FailpointsRecoverWithoutPhantoms`（逐记录类型注入后恢复）；"COMMIT synced 但 SQL 未完成"的**幂等重放专项未确认** |
| B4 | 分别注入 data write、data sync、directory sync、PREPARE、COMMIT、SQLite commit、ack 丢失；逐项检查 DURABLE/INDEXED/COMMITTED | **部分** | 归档的短写 96/96 与系统调用 74/74 覆盖 write/sync/目录 fsync/PREPARE/METADATA/COMMIT；**SQLite commit 注入、ack 丢失两项确认未覆盖** |
| B5 | RebuildIndex 对短尾、CRC 错、digest 错、sequence 回退、未知 critical flag、ERASE 不明、对象表覆盖缺口分别 UNCOMMITTED_TAIL 或 fail-closed | **部分** | 短尾 `uncommittedTailBlocksAppend`、digest 错 `rebuildRejectsCorruptPayload`、ERASE 不明 `eraseTombstoneCorruptionFailsClosed`；**CRC 错、sequence 回退、未知 critical flag、对象表覆盖缺口未确认** |
| B6 | EIO/ENOSPC 不作为"坏数据可删"的证据 | **已覆盖** | 系统调用故障 74/74（`closeout-faults-20260930/syscall-run.log`） |
| B7 | SQLite 损坏/缺失在测试副本重建 | **未覆盖** | 未见针对 SQLite 文件自身损坏的用例（现有的是控制日志损坏） |
| B8 | ERASE 损坏或不明 header 不得复活已淘汰 root | **已覆盖** | `eraseTombstoneCorruptionFailsClosed` |
| B9 | recovery 遇到无法判断是不是 tombstone 的控制日志损坏时 fail closed 保留原文件 | **已覆盖** | `corruptLogFailsClosed`、`controlLogCrashClassification` |
| B10 | active cursor + temp DROP 的 code=6 用例；新路径不做该 DDL | **未确认** | v3 遗留主题，v4 路径不做该 DDL；未找到对应用例 |
| B11 | 重建使用临时 catalog，校验/sync/关闭所有 statement 后原子替换并同步目录 | **部分** | 实现已如此（`RebuildIndexBareLocked`），`v4CacheInterface` 只断言"重建后仍可读"；**原子替换与目录同步本身的断言未确认** |

## C. 调度与资源

| # | 计划要求 | 状态 | 证据 / 缺口 |
| --- | --- | --- | --- |
| C1 | owner失败、waiter有/无快照、cancel、Stop、多个namespace同root、跨进程竞争 | **部分** | 多 namespace 同 root：新增 `sameRootSharesOneStore`、`cacheNamespacesShareOneStore`；跨进程：`crossProcessAppendLease` + 归档"第二实例"；**owner失败/waiter/cancel/Stop 未确认** |
| C2 | 同请求先后任务乱序完成，只能有序发布 | **部分** | `batchingAndFifo`、`asyncCommitPipeline`、`referenceOnlyObjectsAppearInListing`；**乱序完成专项未确认** |
| C3 | HostLimit 接近下限仍有完成窗口，无死锁 | **已覆盖** | `budgetFloorStillHasCompletionWindow`、`hostPipelineDepthTwoNoDeadlock` |
| C4 | page lease 每个只释放一次；D2H 结束前不能释放；hash 结束前不能回收 hostbuffer | **未覆盖** | 属 CUDA 请求路径，纯 CPU 套件测不到 |
| C5 | K 个 pinned slot 循环交错：慢 CUDA event、哈希慢、CommitActor 慢、owner 失败、取消和 waiter join | **部分** | CPU 侧 20 轮×K 槽交错已在 `EXPERIENCE.md:159` 记录通过；**CUDA event / owner 失败 / waiter join 部分未覆盖** |
| C6 | Capture 调用栈没有持模型锁等后台 | **未覆盖** | 需要 GPU + 模型 |
| C7 | 字节预算不下溢，计数归零，dedup 表不会无界增长 | **部分** | `hostPipelineDepthTwoNoDeadlock`（prep_max_depth 有界）、`profileDiagnostics`；**dedup 表无界增长的专项未确认** |
| C8 | 高压时按已批准 D1-overload 策略返回，不伪造成功 | **部分** | `hardRejectIsVisibleNeverFakeSuccess`（拒绝可见、不伪装成功）已覆盖"不伪造"；**D1 策略本身仍未拍板**，故只能算部分 |
| C9 | quota、root sharing、FIFO 删除 parent 而子仍有效、压缩与 reader 并存 | **部分** | `quotaEvictionAndCompaction`、`quotaReservationFailsClosed` 覆盖配额/FIFO/压缩；**root sharing、父删子仍有效、压缩与 reader 并存未确认** |

## 汇总

| 状态 | 条数 | 条目 |
| --- | --- | --- |
| 已覆盖 | 6 | A1、B1、B6、B8、B9、C3 |
| 部分覆盖 | 13 | A2、A4、B2、B3、B4、B5、B11、C1、C2、C5、C7、C8、C9 |
| 未确认 | 2 | A3、B10 |
| 未覆盖 | 3 | B7、C4、C6 |
| 合计 | **24** | §17.1 全部条目 |

**结论：§17.1 目前不能声明"全部覆盖"。** 已知确认缺失的是：SQLite 自身损坏（B7）、页租约/D2H/CUDA 交错（C4）、Capture 栈不持锁（C6）；另有若干条只做到部分或被判未确认，需逐条补测或补证据。
