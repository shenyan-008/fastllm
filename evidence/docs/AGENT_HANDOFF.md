# AGENT_HANDOFF：SSD写核心收尾（2026-09-30最新状态）

本文件和项目根 AGENT_HANDOFF.md、evidence/docs/AGENT_HANDOFF.md 是同一份当前交接。事实核对时间为2026-09-30 21:40后；具体指纹见 CURRENT_MANIFEST.json，文档落盘检查见 DOCUMENT_VALIDATION.json。

## 1. 接手对象和授权

- 项目根：/mnt/nvme/LLM/0925。
- 工作树：/mnt/nvme/LLM/0925/fastllm-ssd-rewrite。
- 分支：feat/ssd-write-core-v4。
- HEAD：e054c9535a8dec08c92fa03d3bcd6e71860bf847。
- base：a9020bef95f48d4acaabe08951d688e98afcbc87。
- master仍为9cc7d06953dbe8ba9a2438e3cceb3c5897253d47，未修改；本轮未提交、未push。
- 用户本轮批准：批准全部交接文档落盘。该批准只覆盖文档收口，不代表新窗口实施批准。此前用户批准过实施计划，但交接材料本身不代替新窗口执行授权。
- 只读免批准，其余依用户批准规则执行；危险覆盖/删除单列影响范围。已批准范围内普通步骤连续完成。

## 2. 当前代码和库

当前库SHA256：77a4b2987e756309320c3bfc9c06a8d22a4346a0e1a352318b73db097136edc9。
路径：build-rewrite/tools/ftllm/libfastllm_tools.so。

本轮仍未提交的实现文件：

| 文件 | 当前SHA256 |
| --- | --- |
| include/utils/disk_prefix_cache.h | 0894e39baa447d6400425e8fbf579018980a8432a6cd9837fe7d3685dfa683fb |
| src/utils/disk_prefix_cache.cpp | 0db7a95d996f6ec222a6d207e8beb3a14ee7275e70ca1a3bf5d7e83d28cb578d |
| src/utils/disk_prefix_format_v4.cpp | 03139dd9df0e963cdfceb52eb35cbe5334199b78c8d81eafbebdf9be2bd635cb |
| test/basic/test_disk_prefix_store_v4.cpp | b4d59111501eb3de3dd03a32af90c99d65c2e64a88796abbd4f3fb14858a0ee7 |

实现diff为248插入/51删除，diff --check通过。本次文档更新另产生文档改动，不能把该实现diff统计当作文档更新后的全工作区统计。

其他待保留项：evidence/closeout-20260930/（新增证据与文档）；历史未跟踪 evidence/list-fix-20260930/disk_prefix_cache.cpp.postfix（用户未决定处置）；空的项目根 .scratch-hostlimit 不处理。

## 3. 本轮实现

### 3.1 METADATA与COMMIT一致性

原checkpoint顺序为OBJECT_BATCH → PREPARE → COMMIT → METADATA。最后一条失败会出现root已发布而checkpoint descriptor缺失。

当前合并checkpoint路径为OBJECT_BATCH → PREPARE → METADATA → COMMIT。CommitBareLocked增加私有可选checkpointMetadata参数，裸对象提交仍可不带descriptor；CommitCheckpointLocked只调用一次带descriptor的CommitBareLocked，仍在同一次root锁内。root与checkpoint descriptor进入同一SQLite投影事务。

RebuildIndex使用pendingDescriptors关联PREPARE；匹配COMMIT后才投影descriptor。没有COMMIT时不应污染之前同key的descriptor。已增加COMMIT后崩溃时对象与descriptor一起恢复的回归。

主要定位：cache.cpp:2898、3063、3102、3257、3337、3379、3483；cache.h:275。

早期尝试过失败后补ERASE，后来已调整为批准计划要求的descriptor-before-COMMIT；当前补丁不是ERASE补救版本。

### 3.2 回滚失败与未完成尾部

format_v4.cpp保留v4_control_rollback，不再被后续通用write/sync错误覆盖。live日志写入统一经过AppendLiveRecord；回滚失败设置appendBlocked，并写meta的append_blocked标记。Open和AcquireLocks读取标记；Rebuild遇到物理UncommittedTail允许恢复前面的完整数据，但持久化禁止追加状态。Commit/Compact返回v4_control_uncommitted_tail；不自动截断、删除或修复历史缓存。

主要定位：cache.cpp:2077、2079、2786、2833、3253、3424；format_v4.cpp:769、778、802。

### 3.3 测试与反证

- metadataFailureDoesNotPublishRoot：descriptor写失败不发布root，重开与重建保持。
- uncommittedTailBlocksAppend：合法完整记录头加200字节真实未完成尾部；已提交数据可读、追加拒绝、日志字节不变、第二次重开仍拒绝。
- v4FailpointOne新增descriptorFound断言。
- FASTLLM_TEST_ONLY_CLOSEOUT=1运行定向收口回归。
- FASTLLM_TEST_FAIL_RECORD_TYPE=metadata仅在FASTLLM_DISK_PREFIX_CACHE_TESTING构建生效，产品库无此注入行为。
- .scratch-closeout-20260930/red-source、red-build以改前cache源码/头文件加新测试和格式层测试钩子组成隔离反证，red-closeout.log退出1；这是有范围限定的反证，并非完整旧产品基线重跑。

## 4. 验证结论与证据

以下路径均相对于worktree。

| 工作块 | 结果 | 证据 |
| --- | --- | --- |
| 最终构建 | 四个Built target、make_exit=0、无error:，仅SM75 | evidence/closeout-20260930/build-closeout-final.log |
| 收口定向测试 | PASS closeout，test_exit=0 | evidence/closeout-20260930/closeout-test.log |
| 完整v4 store测试 | PASS disk_prefix_store_v4，test_exit=0 | evidence/closeout-20260930/store-test.log |
| HostLimit | PASS disk_prefix_hostlimit，test_exit=0 | evidence/closeout-20260930/hostlimit-test.log |
| cache测试 | packedReadReuse断言失败，test_exit=134 | evidence/closeout-20260930/cache-test.log |
| 旧源码反证 | 新增断言抓到descriptor与尾部问题，exit=1 | evidence/closeout-20260930/red-closeout.log |

cache.cpp和format_v4.cpp修改时间20:56；库20:59:48、store21:00:01、cache21:00:15、hostlimit21:00:29，均晚于相关源码。disk_prefix_format_test仍是09-29旧产物，必须重编后才计入当前验证。

packedReadReuse与历史base a9020bef的失败断言相同；不能隐藏、不能宣称整个CPU套件全绿，也不能擅自豁免冻结门禁。

当前77a4库未重跑真实LD_PRELOAD短写/系统调用注入，最终ctest尚未执行；替换同key失败、多实例、跨进程双重故障、独立审计发布语义均还要验证。P1/P2/P3不算最终完成。

## 5. GPU性能与版本边界

本轮修补前用9fc4477a8fa1a0a60ba65e28dd4e94fbe4b6847c8b9c53fe83f863d50b3c8235跑了真interval4096，16K/32K各3轮，每轮4+8个checkpoint，0 skipped，审计3/3且missing_refs=0。

原始目录：build-rewrite/ssd-throughput-v4/current4096-20260930/。
控制台：evidence/current4096-20260930.log。
分析汇总：evidence/closeout-20260930/current4096-summary.json。

该汇总449.1/449.0/458.2 MB/s是唯一对象字节除以export-profile耗时。异步后台prep/actor完整持久化完成时间不在该分母内；runner还把commit-submitted当committed。不能宣称≥149 MB/s持久化门禁已通过。原始数字保留，必须结合PERFORMANCE_CORRECTION.md和current4096-summary-correction.json阅读。

77a4当前库产品已经变化，旧9fc采集不能继承为当前候选通过。历史844.9→533.0 ms属于aad44cf0旧库写路径收益，不等于请求整体快37%。

A/B匹配基线是2486388abbdc9bc12911ea61785869e43d0c690849ea425eae77664473745b37，在已检查的build/evidence位置没有找到该库文件。aad44cf0已经包含优化，e698ac28和S1 5fd69318也不能冒充该基线；A/B门禁保持未通过，不擅自更换基线。

## 6. 接下来顺序与决策

具体执行顺序见IMPLEMENTATION_PLAN.md；验收门禁见ACCEPTANCE_CHECKLIST.md。先核对并完成当前真实故障重放、独立审计和CPU验证，再核对P3、复测真实持久化性能及A/B；证据齐备后才能P4冻结、P5矩阵、P6交付。

待用户决定：D1过载A/B/C；D2精确v3根或隔离测试夹具范围；同root双actor（D保留/A共享/C各root）；imageStore保留或废弃；是否现在运行多模态首/中/尾。上一窗口问过但没有答案，继续不等于选择。

P3静态待查点（尚未运行定论）：Work在异步受理后coordinator->Complete，Wait只检查模型queue/working/credits/D2，StorageProfile(false)不drain；应核对prep/actor真实排空与预算。PutMetadataLocked无AcquireLocks，同root实例锁序需查证。历史重建LiveBytes=0记账问题见P1原报告。不能把疑点宣称已复现故障。

## 7. 保护、备份与收尾

- 原规格fastllm/SSD_CACHE_REWRITE_PLAN.md在主仓，含用户内容；禁止覆盖/提交。本轮计划保存为closeout/IMPLEMENTATION_PLAN.md。
- 根DATA_PROTECTION.md、LIMITS.md缺失；原方案第63行记载用户确认从未建立，不重复问、不创建。
- 不动master、不push、不改线上build-fastllm、不删证据、不碰权重、不用pgrep -f/pkill -f。
- 所有编译/测试临时文件在项目内；make -j36、仅SM75、同一build一个make，长任务setsid nohup。
- 报测试前核对mtime、Built target、make_exit=0、error:与实际库映射。
- 每次提交前给计划条款→是否满足→证据；未满足不冻结。250K只在全部前置通过且另获执行批准后跑一次。
- 截至本次只读检查，无make/cc1plus/nvcc/cicc/ftllm进程，8080/8081无监听，GPU计算进程空；这是该时点事实，后续必须重查。
- 改前实现备份：build-rewrite/closeout-backup-20260930/，含9fc旧库；prestate.json记录改前状态。
- 文档备份与当前实现快照：evidence/closeout-20260930/docs-backup-20260930/；DOCUMENT_BACKUP.json列出逐文件来源、字节数和SHA。回退覆盖须另获批准，不执行reset。

## 8. 交接文件入口

- HANDOFF_PROMPT.md：可复制到新窗口的完整接手提示词。
- IMPLEMENTATION_PLAN.md：当前最新版收尾计划。
- ACCEPTANCE_CHECKLIST.md：阶段和证据清单。
- PERFORMANCE_CORRECTION.md及JSON更正旁注：防止误继承449 MB/s。
- CURRENT_MANIFEST.json：源码、库、构建配置、二进制和证据指纹。
- DOCUMENT_BACKUP.json、DOCUMENT_VALIDATION.json：改前备份和文档验收证据。
- 原始构建/测试日志仍保留；EXPERIENCE只追加本轮事实，根与仓库副本须一致。

本次任务只做文档落盘，不代表完成产品P6。不要再把旧交接单的已完成段落当当前候选验收结论。

---

## 9. 2026-10-01 更新：P3 修复、真机落盘口径、接下来 5 件

（本节为 2026-10-01 会话追加；以上各节未改动。）

### 9.1 库与代码变化（产品已改，库 SHA 变化）
- 产品库：`77a4b298…` → **`ff93f3d4056b370f9f1309bb4e296c422b84e681e6fe326abf2d4df5bb5116b1`**（`build-rewrite/tools/ftllm/libfastllm_tools.so`）。三处改动：
  1. **修3**：`PutMetadataLocked` 补 root 锁（关闭"不取锁写元数据/分配 sequence"的窗口）；
  2. **修2-B**：新增"已受理未持久化"在途字节记账——`DiskPrefixCache/DiskPrefixV4Store::InFlightBytes()`、`Profile` 增 `inflight_bytes`、模型准入并入 `store_inflight` 预算；**额度释放时机刻意未改**（保持异步提速）；
  3. **新增"落盘完成"打印**（真机测口径用）：
     `[Prefix SSD] v4-durable: key=<hex> seq=<n> objects_bytes=<n> accept_to_durable_ms=<f> wall=YYYY-MM-DDTHH:MM:SS.mmm`
- 验证：`make_exit=0`、7 个 Built target、`error:` 0；`ctest -R disk_prefix` **5/6**（唯一失败为历史既有 `packedReadReuse`，base a9020bef 同断言）；CPU 故障注入**短写 96/96、系统调用 74/74** 全过；记账探针 `0 → 8,389,162 → 0`。
- 改前备份：`evidence/closeout-p3-20260930/fix-backup/`、`fix-backup-2/`、`runner-backup/`、`audit-backup/`。
- 审计脚本 `测试/ssd_audit_cache_v4.py` 现为 `571dd121…`（新增 `object_bytes`）；采集程序 `测试/ssd_write_acceptance.py` 加并发前为 `44724656…`，已支持 `v4-durable` 口径与 `durable_window_MBps_audit`。

### 9.2 真机落盘实测（库 `ff93f3d4…`，**串行单请求**，各 3 轮）
- **interval2048**：审计 4,200,936,080 B；持续 **132.5/132.7/133.6 MB/s**；忙时 ~331 MB/s；逐笔中位 528~541 ms、P95 857~864、max 883/897/945 ms；λ≈1.41 s；`store_inflight` 峰值 418 MiB。
- **interval4096**：审计 2,965,902,520 B；持续 **100.0/99.2/99.3 MB/s**；忙时 ~360 MB/s；逐笔中位 639~647 ms、P95 903~911、max 945/937/962 ms；λ≈2.55 s；`store_inflight` 峰值 540 MiB。
- 两批：`write_skipped`=0、`capture_skipped`=0、独立审计 **3/3**、队列峰值 0。
- **4096 "持续 ≥149 MB/s" 按字面未达**；算术显示原因是**产生节拍**（1800 tok/s → 每 2.2756 s 一个检查点 → 上限 108.6 MB/s），**不是落盘**；要持续 149 需每检查点 339 MB（现 247）。
- **关键缺口：并发完全没测**。store 写盘是单 actor 串行，并发 C 个请求到达速率≈C 倍；149 正好落在 C≈1.4，说明该门禁是冲**并发场景**定的。**在补并发前，禁止对"落盘及格/不合格"下任何方向性结论。**
- 原始日志：`evidence/closeout-p3-20260930/run-2048.log`、`run-4096.log`；分析：`evidence/closeout-p3-20260930/THROUGHPUT_ANALYSIS.md`。

### 9.3 接下来 5 件（按用户确认的顺序）
1. **并发落盘测试**：给 `测试/ssd_write_acceptance.py` 加"同时发 N 个请求"；跑 **C=2/4/8**；每档量真实落盘吞吐（审计字节÷落盘窗口）、队列/在途峰值、有无积压与丢点、逐笔 P95/最大；判据：队列不持续为正、不丢点；对照 149。
2. **盘的持续写带宽上限**：并发吃满时测到的即硬件天花板；用它判断 149 对这台机器是否合理。可与第 1 件合并。
3. **正确性补测**：正常停（SIGTERM）/强杀（kill -9）后重启；小配额逼产品**真实淘汰**一次、**真实压缩**一次，再对账/重开/重建。
4. **A/B 基线 `2486388abbdc9bc12911ea61785869e43d0c690849ea425eae77664473745b37`**：目前找不到；找不到就**保持 A/B 门禁未通过**（不换库冒充）。
5. 之后才是 **P4 冻结 → P5 七行矩阵 → P6**。

### 9.4 用户已定事项与前置规则
- **v3 旧缓存：不管**（旧缓存一次性；v3 只读路径已有 CPU 测试覆盖）。
- **同根双实例编号重复：先不动**（属"保留/共享/各根"待用户拍板；实测日志 `…8,9,10,9,10,11…` → 双方 `RebuildIndex` 报 `v4_control_sequence`）。
- **每次构建或 GPU 实测前必须跑前置检查**：CPU<50%、内存足、`nvidia-smi` 可用、NVMe 闲、目标端口空；**检查到启动之间被抢则重新检查**，不用旧快照；端口被别人占用则停止，不发请求。
  **GPU 占用规则（2026-10-01 用户放宽，取代本行旧措辞）**：所需 GPU（5–9）**有他人的计算进程/显存占用/利用率则等待**；**若空闲则允许直接使用**（GPU0–4 的占用与本任务无关）。`nvidia-smi` 查不到时**不得**当作空闲。

### 9.5 三份清单的对应关系与当前完成状态（2026-10-01，防混淆）

历史上出现过三份"待办清单"，固定对应关系如下：

- **清单甲（最早，"继续顺序"，8 项）**：①只读复核 ②真实短写/系统调用重放 ③审计发布语义 ④重编+ctest ⑤P3 核查 ⑥真机测 2048/4096 ⑦A/B ⑧P4→P6。
- **清单乙（用户批准"顺序按 1→6"的那份，6 项）**：1 加"落盘完成"打印→重编；2 上真机测 2048/4096；3 正常停/强杀演练；4 真实淘汰/压缩；5 v3 不管；6 同根双实例先不动。
- **清单丙（发现"并发未测"后重排，5 项）**：1 并发落盘（C=2/4/8）；2 盘持续写带宽上限；3 正确性（正常停/强杀 + 真实淘汰/压缩）；4 A/B 基线；5 P4→P6。

对应：**乙2 = 丙1**（并发就是乙2 漏掉的那块）；**乙3+乙4 = 丙3**；乙5/乙6 是用户已定决定，不在丙；丙新增"盘带宽上限"。

#### 已完成（有证据）

1. 甲① 只读交接核对（HEAD/diff/库SHA/日志/进程/端口/GPU）；
2. 甲③ 独立审计补漏 + 对抗验证（`测试/ssd_audit_cache_v4.py` 现 `571dd121…`，含 `object_bytes`；修好两处误报）；
3. 甲④ 重编 format/storage/coordinator + `ctest -R disk_prefix` = **5/6**（唯一失败为历史既有 `packedReadReuse`）；
4. 甲② 真实短写/系统调用重放（短写 **96/96**、坏盘 **74/74**、第二实例）——对象是 `disk_prefix_store_test.dir` 目标文件，**不是产品 .so**；
5. 甲⑤ P3 四疑点静态核查（`closeout-p3-20260930/A-drain-report.md`、`B-budget-lock-report.md`）；
6. 修2-B（在途字节如实记账）+ 修3（`PutMetadataLocked` 加锁）+ "落盘完成"打印（库 `ff93f3d4…`；重编/ctest/回归/探针全过）；
7. 真机**串行单请求** 2048/4096 各 3 轮（口径与数据见 §9.2）；
8. 记录：`EXPERIENCE.md` 追加 3 条、`THROUGHPUT_ANALYSIS.md`、本交接单 §9。

#### 未完成

> **2026-10-01 后续更新**：以下第 1–4 项**均已完成**——并发 C=1/2/4/8（各 3 轮，见 `THROUGHPUT_ANALYSIS.md` §3.6）、盘持续写带宽（store 单写者 203/440 MB/s、裸盘 1.1–2.5 GB/s，见 §3.3–3.5）、正常停/强杀（`STOP_KILL_REPORT.md`）、真实淘汰/压缩（`ERASE_COMPACT_REPORT.md`）。

1. ~~并发落盘测试 C=2/4/8（乙2/丙1 的缺口）~~ ✅ **已完成**；
2. ~~盘的持续写带宽上限（丙2）~~ ✅ **已完成**；
3. ~~正常停（SIGTERM）/ 强杀（kill -9）演练（乙3）~~ ✅ **已完成**；
4. ~~真实淘汰 / 真实压缩 演练（乙4）~~ ✅ **已完成**；
5. **A/B 基线 `2486388a…` 缺失 → A/B 门禁未通过（丙4）**；
6. 149 MB/s 门禁口径未定性（等并发数据）；
7. 未覆盖：真实 ERASE/compact 后的缓存、并发、v3（v3 已定"不管"）；
8. 历史重建 `LiveBytes=0` 记账问题未处理（见 P1 原报告）；
9. 模型层 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB`（2048MiB）无 CPU 单测覆盖；
10. 同根双实例编号重复未修（用户定"先不动"）;
11. **P4 冻结、P5 七行矩阵、P6 交付、250K 均未做**。

**结论（2026-10-01 上午口径，已被 §10.1 取代）：不能说"做好了"。当前状态 = "实现 + 串行验证基本完成；并发与正确性补测未完成"。**

---

## 10. 2026-10-01 第二轮更新：真实占用、同根单 actor、阶段性提交

### 10.1 更正 §9.5 的结论行

§9.5 末尾那句"结论：不能说做好了……并发与正确性补测未完成"是当日上午口径，已被同节 187 行的更新取代——并发 C=1/2/4/8、盘持续写带宽、正常停/强杀、真实淘汰/压缩**均已完成**。当前状态以本节为准。

### 10.2 产品改动（两处，已提交）

产品库：`ff93f3d4056b370f…` → **`c6650e8ac63d3d5e388a7dc52f6c1aa3c85c78dc95add6889e42440ff5393de6`**。

1. **重建/压缩后的真实占用**：旧 `RebuildIndexBareLocked` 发布 root 时写死 `roots.bytes=0`。而 `LiveBytes()=SUM(bytes) WHERE live=1` **同时是写路径的配额与 FIFO 淘汰判据**（`cache.cpp:3021` 写前、`:3195` 写后），归零等于"`--prefix_cache_disk_gb` 上限形同虚设"——不只是显示错误。现改为"按 sequence 从旧到新，把每个可达对象只算给第一个引用它的 live root"，与写入路径"只计本次新写对象"的口径一致。
2. **同根单 actor**：新增 `DiskPrefixV4Store::OpenShared()`，按 canonical `<dir>/v4` 做进程内 `weak_ptr` 注册复用；配额不一致 fail closed（`v4_shared_quota_mismatch`）。`DiskPrefixCache::Impl` 的 v4 分支改用它，因此 `qwen3_5_persistent.inc` 里 target / features 两个 namespace 自动共用一个 store，**模型层无需改动**。此前两个 actor 各自缓存 sequence，实测写出重复序号 `…8,9,10,9,10,11…` → `v4_control_sequence`。

### 10.3 验证（仅 CPU；真机未跑）

- `make_exit=0`、8 个 Built target、无 `error:`、架构 SM75。
- 新增 3 个用例单独跑 **PASS**；完整 v4 store 套件 **PASS**；`ctest -R disk_prefix` **5/6**（唯一失败仍是基线既有 `packedReadReuse`，base a9020bef 同一断言）。
- **变异反证**：撤掉两处修复后新用例 **7 条断言失败**，装回后全过。
- **真机（GPU）完全未跑**；库指纹变化后，此前真机数据按纪律作废。
- 证据目录：`evidence/fix-livebytes-merge-20261001/`（含 `SUMMARY.md`、构建日志、新用例日志、反证日志、指纹）。

### 10.4 阶段性提交

分支 `feat/ssd-write-core-v4`，**未 push**，master 仍为 `9cc7d06953dbe8ba9a2438e3cceb3c5897253d47`：

| 提交 | 内容 |
| --- | --- |
| `de1e6ea5` | 存储层：发布原子性、尾部 fail-closed、在途记账、真实占用、同根单 actor |
| `a9d5c3a6` | 模型层：store 在途字节计入主机预算（只记账，不改行为） |
| `a90b2c0a` | CPU 测试：故障注入、自检清单、HostLimit、真实占用与同根共享用例 |
| `36014212` | 交接单与经验记录 |

未跟踪的 `evidence/` 目录（含 34 GB 原始数据）**未提交**。

### 10.5 用户本轮裁定

- **149 MB/s 门槛：跳过**（本负载下由产生节拍封顶 108.6 MB/s，非落盘限制）。
- 多模态首/中/尾：**以后跑**。
- 407 ms 请求线程优化：**做**（建议与"写侧复算接入并行哈希池"合并成一次产品改动）。
- 阶段性 Git 提交：**做**（已完成）。
- 34 GiB 测试残留：保留不删；v3：不管；shutdown drain（修1）：不做。
- 新老 A/B 对比：**放到最后**（需按提交 `5e81c371` 重编参照库；重编指纹未必等于 `2486388a`）。

### 10.6 仍未定 / 未做

真机重跑（等产品改动收敛后只跑一次）；极端过载压力测试（先测再定 D1 的 A/B/C）；写侧复算是否默认打开；提交控制面 P95 ≤300 ms 建议值是否必须；P4 冻结 / P5 七行矩阵 / P6 / 250K。

---

## 11. 2026-10-01 第三轮更新：失效开关翻默认、B7 修复、用户红线与规则补录

本节由决定台账（`evidence/decision-ledger-20261001.md`，从持久化会话历史提取 66 条用户决定 + 4 条疑似遗漏）查出的缺口补录，以及本轮批次的实测状态。

### 11.1 用户红线（此前未落盘，必须作为所有改动的前提）

**缓存完整性零偏差**：不允许任何完整性缺失，**不允许改动缓存字节**（GPU 直出的缓存必须原样落盘）。用户原话：

> "缓存命中的核心是缓存完整性不可有任何偏差……一旦有任何偏差的话，SSD 缓存命中毫无意义。"

对应实现事实：写盘路径无任何压缩/变换；命中前的逐对象 SHA256 与重建时逐对象 SHA256 都是**强制、关不掉**（v4 `Impl::ObjectBytes()` 无条件校验）。任何为"凑指标"而放宽校验的改动一律禁止。

### 11.2 已裁定但此前未记录的事项

- **407 ms 激进版：不做**（安全版已实测拿到约 61% 的可重叠空间；激进版要动热路径顺序不变量，端到端收益约 0.5%）。
- **汇报规则（常驻）**：此后每次回答必须附带"要我拍板的 / 未完成的 / 未做的"。
- **常驻授权（常驻）**：后续**没有待拍板项、没有冲突、没有卡住时，一律可以继续推进**，不必逐事请示。
- **子代理措辞更正**：用户原话是"允许使用子代理时**必须使用**"（不是"不冲突下才使用"）。

### 11.3 本轮批次进展（库指纹与验证状态）

| 项 | 状态 | 证据 |
| --- | --- | --- |
| 默认主机预算 512 → 2048 MiB | 源码已改，已编译 | `HostLimit()` |
| 写侧复算**默认打开**（写侧 `StrictWriteVerifyEnabled()` 默认开；v3 读路径 `StrictVerifyEnabled()` 保持默认关） | 已编译、ctest 5/6 | 见下 |
| **B7 修复**：索引库确认损坏（`not a database`/`code=26`/`code=11`/`malformed`/`file is encrypted`）→ 改名 `*.corrupt-<ts>` 留证 → 照控制日志重建；EIO/ENOSPC 不降级 | **实跑 PASS** | `b7-run3.log`：`catalog was corrupt (…code=26); renamed to *.corrupt-… and rebuilding…` → `PASS b7` |
| 翻默认暴露并修掉的**真 bug**：复算把"只引用条目"（`bytes` 为空）也算摘要 → 合法提交被误判 `v4_object_checksum` | 已修（跳过空 bytes 条目） | 修前 `disk_prefix_store` FAILED；修后 5/6 |
| 三处旧断言同步（`:293/:492` 改 `>0`；`:554` 改显式 `setenv("0")`） | 已完成 | `test_disk_prefix_store_v4.cpp` |
| 统一 runner 增加"每阶段启动前等 GPU5-9 显存回落" | 子代理交付（仅语法级验证） | `测试/run_write_core_acceptance.py`，sha256 `0a96000e…` |

**当前库指纹**：`d2d93a9db4bb74a8e47482f4b115112cf806a9034763a2984e7e95d1e02e6340`（`make_exit=0`、0 错误、7 Built target；`ctest -R disk_prefix` = 5/6，唯一失败为基线既有 `disk_prefix_cache`）。

### 11.4 下一步（未完成）

保最新、丢最旧（模型层淘汰最老排队项 + store `CancelOldestPending`）→ 一次编译 → ctest + B7 → 压测复跑（断言 2048 档 0 丢点、低预算档最新必被持久化、额度无泄漏）→ 真机重跑（一次）→ 阶段提交 → 新老 A/B → P4/P5/P6/250K。

---

## 12. 2026-10-01 实测数据入档（过载六档 / 407ms / B7 / 保最新）

### 12.1 极端过载六档（库 `c6650e8a…`，`interval`/并发/主机预算）

| 档 | 丢点 | 原因 |
| --- | --- | --- |
| 512 / C=1 / 2048 MiB | 0 | — |
| 512 / C=8 / 2048 MiB | 0 | — |
| 512 / C=8 / 512 MiB（**旧默认档**） | 20 | host_budget |
| **2048 / C=1 / 512 MiB（目标负载）** | **5** | **全部 host_budget，且丢的正是最新 5 个**（tokens 22528..30720，缓存前缀停在 20480） |
| 512 / C=4 / 256 MiB | 56 | host_budget |
| 256 / C=8 / 128 MiB | 112 | host_budget |

队列峰值恒 0（不是积压，是准入直接拒绝）。⇒ **默认预算改为 2048 MiB**（目标负载 0 丢点）。

### 12.2 407 ms 安全版（spec 打包与 linear 段并行）

97 个真机样本：`spec_hidden_ms` 中位 **51.6**（最大 91.1）；写路径墙钟 ≈**547 → 487.5 ms（−11%）**；
`linear` 段未被拖慢（+1.6 ms）；`write_skipped=0`。**激进版经用户裁定不做**（安全版已拿到约 61%
可重叠空间；激进版要动热路径顺序不变量，端到端收益约 0.5%）。

### 12.3 B7（索引库损坏）与"保最新"（截至 2026-10-01）

- **B7 已修并实跑 PASS**：确认损坏（not a database/code=26/code=11/malformed/encrypted）时把
  catalog(+wal/shm) 改名 `*.corrupt-<ts>` 留证后照控制日志重建；EIO/ENOSPC 不降级。
- **保最新（丢最旧）尚未在真机生效**：三档过载复跑（库 `32af6b12…`）丢点 5/20/112，
  **原因全部是 `host_budget_no_victim`，与改动前完全相同**。根因：FIFO 深度 2，预算告急时作业
  已全部 `posted`（已交给 actor），按保序约束不可取消。⇒ 下一步把取消扩到"已投给 actor 但尚未写
  COMMIT"的作业（actor 提交前检查 `cancelRequested`），方案见
  `evidence/stress-overload-20261001/PATCH-cancel-in-actor.md`。
- 目前真正生效的缓解是**默认 2048**；丢点现在**可见且有归因**（`host_budget_no_victim`），不静默退化。

## 13. 用户裁定与"不做"清单（口径固化，2026-10-01）

### 13.1 门槛与口径
- **149 MB/s 持续门禁：已裁定跳过**。本负载下由产生节拍封顶（4096 间隔 → 每检查点 247 MB / 2.2756 s
  ⇒ 上限 108.6 MB/s），非落盘限制；报告需并列 忙时 ≈360 MB/s 与 真实时间 ≈100 MB/s 并写明原因。
  主判据改用"不积压"四条：每检查点 ≤1.72 s、μ ≤ λ/1.2、队列不持续为正、零丢点。
- **提交控制面 P95 ≤300 ms：仅作建议达标，不作为门槛**（实测中位 639–647 ms、P95 903–911 ms，记录在案）。
- **极端过载最终条文**：预算够时零丢点；预算不足时**丢最老、保最新**并**如实记录**丢点
  （当前实现只做到"丢最新且标注 host_budget_no_victim"，真机未生效，见 §12.3）。
- 小报告入库、**34 GB 原始数据永不入库**。

### 13.2 已裁定"不做"
- **额度提前释放不改**——只做"如实记账"。
- **v3 旧缓存：不管**（不挂载）。
- **shutdown drain（修1）：不做**（用户问过意外断电/必须关机的情形后定）。
- **34 GiB 测试残留：保留不删**。
- 同根双实例：**已由 `OpenShared` 修好**（不再是"先不动"）。
- 根 `DATA_PROTECTION.md` / `LIMITS.md`：用户已确认**从未建立**，不创建、不重复追问。
- **子代理**：用户允许"不冲突下并行使用"；本会话约定：子代理只做不编译、不占 GPU、不写 git 的工作。

### 13.3 常驻规则
- **汇报规则**：每次回答必须附带"要我拍板的 / 未完成的"。
- **常驻授权**：后续没有待拍板项、没有冲突、没有卡住时**一律可以继续推进**。
- **阶段性 git**：每个工作块结束时提交（中文、按关注点拆分），不 push、不动 master。

---

## 14. "保最新、丢最旧"三轮修复与三次真机验证（2026-10-01 收口）

用户要求"极端过载时必须保最新、允许丢旧"。为落实它，本会话做了**三轮**实现，每轮都做一次性编译验收
（7 目标、ctest 5/6、B7 PASS、CANCEL PASS），并各做一次真机过载复跑。**结论：当前架构下未达成。**

| 轮 | 改动 | 真机复跑结果 | 库指纹 |
| --- | --- | --- | --- |
| 1 | store 层 `CancelOldestPending`（只取消 `!posted`）+ 模型层接线（准入已 Accepted 后取消） | 目标负载 **5**、极端 **112**，**全 `host_budget_no_victim`** | `32af6b12…` |
| 2 | actor 层协作式取消（`committing` 认领）+ 选择器 `break`→**`continue`** | **逐项相同**（5 / 112，全 no_victim） | `d0ee542a…` |
| 3 | 修正准入顺序：`budgetPressure = hostBudgetExceeded ‖ CapacityUnavailable` ⇒ **先取消 → 重试 `TryAdmit`**，reason 拆三态 | **逐项相同**（5 / 112，全 no_victim） | `72019c03…` |

**根因（代码实证）**：`TryAdmit` 在预算不足时返回 `Admission::CapacityUnavailable`
（`disk_prefix_write_coordinator.cpp:85/:110`），而第 1 轮把取消写在"准入已 Accepted 之后"⇒ 预算一满
取消块根本不执行；第 3 轮修好了这个顺序问题，但真机仍不触发，说明**取消窗口本身≈0**：
单 actor + FIFO 深度 2 的形态是 `[A 正在提交, B 已 posted 未认领]`，而预算真正告急时那一笔**已进入
`committing`**（actor 已开始写盘、不可逆），`committing` 之前的窗口只有微秒级。

**可选路线（待用户拍板，不得自行选）**：
- **甲** 改架构：提高 FIFO 深度 + 让 actor 在写第一条记录前留出**显式可取消检查点**（先把整批记录
  缓冲建好再统一 append），把窗口从微秒扩到毫秒；代价=动 actor 提交节奏（并发关键路径重构）。
- **乙** 务实：把"过载时保最新"标为**未达成**，靠**默认预算 2048 MiB**（目标负载实测 0 丢点）避免；
  丢点保持可见（`host_budget_no_victim`），不伪装成功。
- **丙** 改准入策略：改为"**最新优先**"的准入队列，从受理侧避免"老的占住预算"，不需要事后取消。

**当前必须如实表述**：目标负载靠默认 2048 达到 0 丢点；**过载时丢的是最新**，原因标注
`host_budget_no_victim`；**用户要求的"过载时保最新"尚未实现**。相关证据：
`evidence/stress-overload-20261001/{run-keepnewest.log,run-continue.log,run-retryadmit.log}`、
`DESIGN-cancel-oldest-pending.md`（§1–§9）、`PATCH-cancel-in-actor.md`（子代理只读取证 356 行）。

---

## 15. 过载策略裁定（2026-10-01）：**路线 A —— 只用额度扩张兜住，"极端时保最新"记为未达成**

用户裁定：**甲′ 不做**（延后取消时机不安全：配额预约会先退休别人的旧检查点，若这一笔随后作废，
等于为未写成的检查点牺牲他人缓存，违反数据红线）。**甲/丙 也不做**。

**因此当前生效的过载策略 =**
1. **主机额度启动时自动扩张**：显式设 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB` 时精确使用（保留故意压小
   额度的过载测试能力）；未设置时取 `clamp(可用内存 − 4 GiB 安全余量, 2048 MiB, 上限)`，上限默认
   **8192 MiB**（`FASTLLM_PREFIX_CACHE_HOST_LIMIT_MAX_MB` 可改）。本机 MemAvailable ≈50 GiB ⇒ 取 8192 MiB。
   采集脚本默认**不再传**该参数（`SSD_HOST_LIMIT_MB=0`），故正式验收会用到扩张。
2. **极端过载（额度顶到上限仍不够）时**：仍**丢最新**，原因打印 `host_budget_no_victim`
   （可见、可审计、不伪装成功）。**"保最新"未达成，已如实记入文档，不再作为冻结门槛。**

**判据与边界**：正常/目标负载（16K/32K、interval 2048/4096、C=1 与 C=8）在 2048 MiB 下已实测 0 丢点；
扩张后上限翻到 8192 MiB，余量更大。**256K 上下文与"额度打到上限"的极端场景未测**，属已知未验证项。

**取消机制的去留**：`CancelOldestPending` / actor 层 `committing` 认领 / 先取消后重试准入 三处代码**保留**
（CPU 用例通过、行为安全、诊断齐备：失败时打印 FIFO 现场），但**在目标负载下不会触发**，文档不得
据此宣称"过载时保最新"。

---

## 16. P5 七行矩阵与 P6 交付状态（2026-10-01 收口）

**P5（冻结候选 `65d7791d…`）**：七行中 **5 行已跑且全部零丢点/审计通过**——
① 文本 16K/32K interval2048（3 轮）、② 三路不同前缀 32K（3 轮）、③ 三路相同前缀 32K（3 轮，含 6 次
满长度 30720 命中）、⑤ 真正 interval4096（3 轮）、⑦ shutdown（2 轮）；
**④ 多模态首/中/尾：用户裁定"以后跑"（未跑）**；**⑥ 旧 v3+strict：用户裁定"v3 不管"，该行不适用**。
额外：并发 2/4/8 各 3 轮、写入途中强杀+重启、真实淘汰/压缩、**独立审计 19/19 目录通过**、
A/B 同机相邻各 3 轮（候选 554.0 ms vs 同源码参照 998.2 ms，**快约 44%**）。

**P6**：交付汇总见 `evidence/machine-accept-20261001/P6-DELIVERY.md`。**未达成/未覆盖**必须随交付
一起说明：极端过载时保最新（路线 A 未达成）、多模态、真断电、真多进程、256K、额度上限、
服务层 EIO/ENOSPC、**250K 未执行**。**因此本会话结束时状态 = "冻结候选 + 主要验收通过"，不等于
"最终交付完成"**（250K 与多模态仍缺，需用户另行批准）。
