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
