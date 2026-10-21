# 新AI追问：执行归属、计时口径、master覆盖与45提交审计（2026-10-21）

以下只读核对，不启动/停止服务，不构建、不重跑CPU或GPU。原始审计收据：`logs/handoff-questions-audit-20261021-r1/` 与 `...-r2/`。静态结论不等于性能排除。

## master身份与覆盖更正

不能把用户口述“从不复现”的历史版本强行绑定到某SHA。本轮有明确部署收据的master为 **5aeae878**（提交2026-10-20 07:37:57+08），2026-10-21 12:49:33部署、12:51:04核验，API **51097**，库 **06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba**，日志 `logs/user-deploy-debugrepair-20261021T044933903270Z/`。不能认定它是10-05以前不含L2/spill的master。

**更正此前交接遗漏：并非只有4K。** 助手只发过两条master4K/256，但该实例随后有用户实际请求。原始raw按publicID能对齐的>=100K请求有14条；最大输入 **131521**，复用 **126464**，重算 **5057**，输出 **2849**、APIok，时间15:12:37.898–15:13:25.843(+08)，ID `fastllm-Qwen3.8-27B-FP8-a8eb449321274cd58d9cee6771193555`。另有117286/复用110208/输出3655且APIok。不能再写“master>=100K完全未测”。

原始日志另有116325输入/复用18688/重算97637/预填充105449.358ms的native summary，**缺publicID**，不凭整数handle强配终态。以上APIok不证明用户无停顿，也不证明native_closed；不同请求/缓存与冷长prefill不能混成严格AB。完整逐请求表和固定raw前缀在r2/MASTER-ALL-REQUEST-COVERAGE.json、MASTER-RAW-PREFIX.log（大小SHA已冻结）。

master没有 `prefill_chunk_profile` 事件，也没有同口径target/draft/checkpoint段计时。因此没有可与candidate严格比较的“块间最大间隔/最长无进度”测量；旧稀疏progress不能替代真实chunk边界。不能用master短测成功否认故障。

## 18:41与18:51切换：哪些能证实

18:41:20的5613运行旧 `debug-evidence-repair-20261020-r1/production` / d28cc597，native build_info为5a4b2d04；**不含3ae254c1 ledger修复**。18:51:30的36371仍是该旧包。两者同一父bash **5093**，用户 **sy(UID1000)**，**pts/3**、session48；记录只支持归属此终端会话，不能识别具体输入者或授权。

我没有执行这两次启停；本会话原始动作记录中没有它们的启动/kill指令。运行目录确实只有raw/server/user三个日志；**找不到完整原始shell部署命令、授权收据和5613退出码/信号**。不能把用户贴过的模板或从argv还原的命令伪称实际部署脚本，更不能回填授权。可恢复的完整API argv和部分环境在snapshot-device-copy-repair.../CURRENT-OBSERVED-SERVICE.json，显示器argv在后续服务快照；缺失的shell环境/重定向不能证明。

raw只有Started server process[5613]、[36371]，无正常shutdown/Finished/KeyboardInterrupt/崩溃栈。journal的该时间窗/_PID5613没有条目；coredumpctl未安装。**无法区分SIGINT、kill、崩溃或其他退出原因**。f2010a82没有abort/cancel/finish/native_closed只能说明记录缺口；不能推断未取消，不能断言SIGKILL。也不能把旧71839的SIGINT收据套给5613。是谁、为何退回旧包以及139495停止活动的执行者，现有证据均无法回答。

## 5613是否真的没有线程级现场

**本AI确实没有采集10:49:43–10:51:30Z期间的/proc/5613/task/*/stat、strace、perf/gdb。** 全logs文件名/内容索引未找到可归属于该PID、该时间段的线程级现场。已保存的/proc/5613/stat是10:47:06的进程级样本，不能代替线程级hotspot。其他旧run诊断不是5613。旧 `stall-cpu-sample-20261020.../cpu.perf.data` 实际0字节，perf-record.log为权限失败，不能引用成有效采样。

审计只能覆盖本会话和当前可读logs；不能声称证明其他人在机器别处从未采样。r1/LOG-PATH-INVENTORY.json、all-logs-thread-evidence-search.json、ACTIONS-PID-MATCHES.json保存范围与命中。没有“藏在handoff-current之外但本AI已取得”的5613现场。

## 306.425ms的准确口径

| 边界 | checkpoint_call_ms |
| --- | --- |
| 2048 | 139.572023 |
| 4096 | 166.852865 |
| 合计 | 306.424888 |

它包住**整个context->TryRecordPagedCache(this)**，包含线性状态快照、DFlash KV/proposal快照、发布、`Capture`中的身份/准入/页引用/事件登记/SSD入队，返回后还包括外层RecordPagedPrefixProducerEvents和paged Record调用；不是纯线性D2H。是host调用墙钟，无新增计时用CUDA同步，但包含原代码cudaMemcpy D2H等同步等待和锁等待。新增计时只量已有调用，不把它们变成异步。

20秒行在旧包日志snapshot的830246行：tokens2048，service_ms20190.2、end_to_end_ms20190.3、total_ms9259.3、d2h_ms5169.5、commit_ms3437.3。**service_ms为后台Export入口→打印的单作业墙钟，end_to_end为入队→打印，total_ms为所列分项之和，不是同一个分母。capture_cpu_ms是Capture会话累计，export_protected_bytes是全局峰值，不能当该job载荷或该次同步Capture耗时。** 此行本身无publicID，需要job/key进一步关联。

同一4K实验的后台2048/4096导出service_ms为816.5/756.6ms；它们也不是139.6/166.9ms的请求线程检查点。不能将20s÷306ms解读为65倍修复收益。前文把306ms简写成“线性状态D2H耗时”不准确，本节纠正。

## 容量采样与L1busy

`GetCacheCapacityObservation`确实尝试拿L1锁：先try-lock capacityObservationMutex，再逐个try-lock每个manager->pageIndexLocker；任一失败就busy，释放本次已取锁。ca4e4629以后成功时会同时持所有所需pool锁采样，范围内有临时vector/map/字符串分配；L2与writer memory同样有try-lock。RequestStatusMutex是另一把阻塞mutex，不与capacity锁混为一把。

Python心跳线程每秒调用status provider→get_request_status_llm_model→容量getter；另有首尾查询。它不是每个forward内直接执行完整容量采样，但forward会写状态registry并竞争相关mutex。采样持锁时也可能短暂影响forward。

**f2010a82的busy能证明采样当时未获取layout或某个pool锁，不能证明请求线程连续持同一锁52/73秒。** 没有哪把锁/owner TID/等待堆栈记录，无法区分request、导出线程或其他持有者，更不能排除长循环与反复短持锁。该请求运行旧d28：有742/ca4容量功能，但没有9bb新diagnostic registry、69e计时或84并行路径；后面三者不是此次旧包故障的必要条件。

## 9bb、69e、84的明确设计边界

9bb debug模式下确实增加全局诊断mutex、每operation起止时间、gettid、string/map/vector/shared_ptr分配；首次operation/resource/thread栈最多16组/请求，每次backtrace最多8帧并dladdr，捕获在registry锁外，但仍在调用线程同步完成。不是“完全后台、零开销”。没有新CUDA同步API，不等于无锁/分配/回溯回退。

69e collector使用固定栈array，debug真实请求每块6次新增host时钟，**没有cudaEvent、CUDAstream/device同步或拷贝API新增**。但事件通过FastllmEvent，仍拿publicID/status/output锁、格式化/分配并fflush。因此只能说“无新增CUDA同步”，不能说“整个诊断零锁零分配零开销”。

84的静态相对顺序为：target→DFlash append/proposal→linear各设备复制全部join→DFlash KV/proposal快照→发布snapshot→Capture入队→外层paged Record→下一chunk。DFlash快照至Capture后缀及外层checkpoint调用点与父提交逐字节一致，见r1/ORDER-INVARIANT-REVIEW.json；入队位置未后移，但实际墙钟时刻与worker调度必然可能变化。

**join在linear复制helper中，发生在mtpCacheMutex、全局snapshot发布锁、Capture mutex这些后续锁之前。helper未显式取pageIndexLocker；没有线程现场，不能100%证明所有调用者外层未持任何池锁。** 复用的MultiCuda dispatcher非persistent异步分支含ForceDeviceSync/worker后SyncDevice，异步分支有event依赖；84引入对它的调用，CPU stub未覆盖真实CUDA同步/producer流正确性。84只是缩短同步linear复制的候选，**不能称修复P0长停顿**。

## ledger生产线与授权

3ae254c1不是临时实验，09:10已有生产切换收据，修复应保留；84包含它（merge-base祖先检查rc0、header仍kMaxVisits64），不需要在“保留ledger代码”和“84候选”之间二选一。若要因果验证52秒问题，先以含ledger但不含84并行的已知包做单变量基线更清楚；直接84 T1只能测试组合候选，不能单独证明ledger对52秒的收益。

**没有可复用GPU/T1批准。** 旧r1两短请求已执行且gate=false；master一次4K、5–9/control两条4K亦已用完。不存在未用的T1窗口、长跑额度或自动重启批准。只读核对/CPU探针与GPU授权分开；下一轮实机、预算和命令须由用户明确指定。

## CPU探针源码和可复现命令

两份probe源码均13361字节，SHA `b5811d578a7fb2ef40ab672c31b68883c5160d9f1c0c9fe7d1f984e12af00777`：

- `/mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/cpu-planner/probe.cpp`
- `/mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/cpu-sanitized/probe.cpp`

同目录Makefile/二进制存在；生成器在 `fastllm/test/api/test_qwen35_snapshot_parallel_t0.py`。它抽取真实planner，但Data、D2H与worker是CPU stub（std::thread与2ms sleep），不是GPU复制/同步证明。以下只是给用户的未执行重跑配方，输出必须新目录，脚本内部make-j30并实时写actions：

```bash
FASTLLM_T0_TAG="$(date -u +%Y%m%dT%H%M%S%NZ)"
CUDA_VISIBLE_DEVICES='' PYTHONDONTWRITEBYTECODE=1 \
TMPDIR="/mnt/nvme/LLM/0925/build/snapshot-cpu-recheck-$FASTLLM_T0_TAG/normal" \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
 /mnt/nvme/LLM/0925/fastllm/test/api/test_qwen35_snapshot_parallel_t0.py \
 --build-dir "/mnt/nvme/LLM/0925/build/snapshot-cpu-recheck-$FASTLLM_T0_TAG/normal" \
 --log-dir "/mnt/nvme/LLM/0925/logs/snapshot-cpu-recheck-$FASTLLM_T0_TAG/normal"
CUDA_VISIBLE_DEVICES='' PYTHONDONTWRITEBYTECODE=1 \
TMPDIR="/mnt/nvme/LLM/0925/build/snapshot-cpu-recheck-$FASTLLM_T0_TAG/sanitized" \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
 /mnt/nvme/LLM/0925/fastllm/test/api/test_qwen35_snapshot_parallel_t0.py \
 --build-dir "/mnt/nvme/LLM/0925/build/snapshot-cpu-recheck-$FASTLLM_T0_TAG/sanitized" \
 --log-dir "/mnt/nvme/LLM/0925/logs/snapshot-cpu-recheck-$FASTLLM_T0_TAG/sanitized" --sanitize
```

## 逐提交静态结论

冻结范围master..b033f753共45项；不是45项都改了forward。production diff和新增关键调用已逐项保存r2/ALL-COMMIT-SOURCE-INDEX.json及各commit.patch。以下判定针对新增代码路径，不声称已经量化开销或排除回归。

| # | 提交 | 静态结论 |
| --- | --- | --- |
| 1 | `22a95e4a` 补充推理请求每秒状态显示 | Python请求心跳：新增RLock、时钟与事件字典/日志；不改native forward；GIL/日志管道开销未排除。 |
| 2 | `87e71268` 补充每秒状态的时间戳与资源采样 | Python资源采样：新增采样线程/Lock、每秒进程/GPU查询、动态字段；不新增CUDA同步API，可竞争CPU/GIL。 |
| 3 | `51099ee3` 补充 user 视图独立落盘 | 仅显示器user-log写入；不加模型锁/时钟/CUDA同步，日志管道背压仍是间接路径。 |
| 4 | `8c0777a8` 修复缓存重建整读为有界流式扫描 | SSD Open/Rebuild流式读取与缓冲分配改变；非每chunk新增采样；首次Ensure/Open可在请求路径，不能视为永不影响请求。 |
| 5 | `402fd3fa` 对齐元数据值上限修复重建兼容 | 元数据值/记录长度边界对齐；无新增forward锁/同步/时钟API；改变SSD解析/重建接受范围。 |
| 6 | `5d002511` 更新每秒状态与有界重建文档 | 文档加SSD重建相关小改；diff未新增锁/同步/计时时钟API；不归为新forward采样。 |
| 7 | `3305b475` 补充全新缓存实机验证记录 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 8 | `9965204d` 关闭旧缓存遗留项 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 9 | `765bbe40` 新增完整交接与新窗口提示词 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 10 | `317073e4` 交接补充缓存失效与容量显示两项 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 11 | `5c6d727c` 修正交接横幅并补充经验记录 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 12 | `a4182516` 修正提示词代码 HEAD | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 13 | `6dcc3bfc` 缓存路径改指 SSD/20261020 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 14 | `742a2fda` 修正推理状态并补充三层缓存容量观测 | 有native热路径变化：RequestStatusMutex、每块/解码状态时钟/字段分配；每秒容量查询try-lock L1/L2/SSD；setup登记capacity mutex。无新增CUDA同步API，不代表无回退。 |
| 15 | `c2136f1d` 固定观测验收快照并收紧容量标签断言 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 16 | `777f0cb9` 通过公开接口读取持久缓存容量快照 | 容量读取改公开getter转发；不新增forward CUDA同步；沿用SSD capacity getter本身的锁/分配行为。 |
| 17 | `a7fa5549` 记录推理显示修复验收与构建交付边界 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 18 | `23928787` 精简用户终端并支持中英文切换 | 仅显示器投影/翻译；无native forward改动；终端/文件IO可能形成背压。 |
| 19 | `c19d3aa4` 记录用户终端精简与双语验收交接 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 20 | `da7cdb6f` 记录用户实测计量核查与未修复显示缺口 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 21 | `98de2fbe` 记录调试日志诊断能力自审结论 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 22 | `ea591626` 补充缓存失效与停滞诊断覆盖核对 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 23 | `6f38d4e9` 记录缓存失效复现现场与多模态线索 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 24 | `dc437257` 区分旧请求现场与外部新服务日志 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 25 | `75976b88` 定位系统提示词替换导致缓存失配 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 26 | `ca4e4629` 修复断连观测收尾并补齐事实来源 | 有native热路径变化：事件输出mutex、publicID/status registry锁、墙钟/单调时钟、字符串/map分配；L1采样改同时持所有已成功try-lock，SSD内存快照try-lock。未完成性能排除。 |
| 27 | `5a4b2d04` 修正状态兼容并记录联合验证结果 | Python状态兼容修正；无新增C++ forward/CUDA同步；不能拿兼容通过证明无CPU/GIL开销。 |
| 28 | `b8e46241` 修复原生终态后的句柄复用清理 | Python原生终态后句柄所有权/观测收尾；影响API尾部最后状态查询与注销，不是每个forward新锁/CUDA同步。 |
| 29 | `c9203824` 交付断连观测修复构建与部署入口 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 30 | `62f35c4a` 记录新版本实际部署与后台监控 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 31 | `9bb1d7dc` 补齐活跃请求停滞诊断证据 | 有debug热路径变化：诊断全局mutex、operation/batch对象与字符串/map/vector分配、gettid与起止单调/墙钟；首次operation/resource/thread捕获backtrace+dladdr（锁外）。无新CUDA同步API，但不能排除锁/回溯/分配回退。 |
| 32 | `61b70c2d` 修复取消后用户终端状态复活 | 仅显示器关闭owner状态过滤；无C++ forward改动，raw保留；不证明原生cancel已终止。 |
| 33 | `ac75cbc8` 记录停滞诊断实测与新版部署 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 34 | `3ae254c1` 修复缓存账本超限重复全表扫描 | 原ledger mutex继续使用；ObserveL1锁内扫描限64，key书签拷贝/可能分配；不抬cap/删活记录，无新CUDA同步。已合入84祖先链，非临时开关。 |
| 35 | `3ee5bc38` 记录账本修复构建与生产部署 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 36 | `04277297` 明确主分支对照与性能验收边界 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 37 | `aca518ef` 完成空转未闭环状态与完整交接 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 38 | `bc62b275` 记录交接时监控已到期退出 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 39 | `e428c8c2` 记录主线重建与部署待确认 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 40 | `69e2576f` 补充多模态预填充块内阶段计时 | debug真实多模态请求每块新增6次host时钟、栈array；无cudaEvent/stream/device sync/拷贝新增API；新增FastllmEvent仍会拿既有输出/status锁、格式化分配并fflush，不能叫零开销。 |
| 41 | `06395657` 统一后续构建为三十线程 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 42 | `f2139960` 记录四千上下文实测与定位包状态 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 43 | `84af5260` 并行复制各卡线性状态快照 | 有热路径变化：按设备map/vector分组和分配，调用既有MultiCUDA dispatcher并join；该dispatcher的不同分支会同步device或做event等待。linear完成后再draft快照/发布/Capture；不能用CPU stub证明真实CUDA依赖或P0已修。 |
| 44 | `92f58a7a` 补齐长停顿证据与换窗口完整交接 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
| 45 | `b033f753` 补齐完整部署命令与本地数据索引 | 仅文档/测试/记录，未修改生产源码；不新增prefill/forward锁、同步、时钟或动态分配。 |
