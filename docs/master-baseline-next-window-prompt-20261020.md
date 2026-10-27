# 新窗口提示词：master 基准已完成，运行未验收（2026-10-20）

你接手 /mnt/nvme/LLM/0925 的 FastLLM。上一代理已被用户结束，用户只要求完整交接。**先只读核对，不自动改代码、构建、切换版本、部署、重启、回退、清缓存或执行 GPU/模型请求。** 原有 CPU/构建任务已经收尾，不要当成仍在构建，不为接手重跑。

必须完整读取：
1. /mnt/nvme/LLM/0925/fastllm/docs/master-baseline-handoff-20261020.md（最新主入口）。
2. /mnt/nvme/LLM/0925/fastllm/docs/request-observability-handoff-20261020.md（旧运行故障完整原始证据，保留历史）。
3. fastllm/AGENTS.md、LIMITS.md、AGENT_HANDOFF.md、TASK_STATUS.md；请求观测合同顶部最新指针。
4. /mnt/nvme/LLM/0925/EXPERIENCE.md 最新全部 2026-10-20 记录。
每一次行动先实时追加 logs/actions.jsonl 并 flush/fsync；记录失败立即停，不补造旧记录。

当前版本：
- 唯一源码 /mnt/nvme/LLM/0925/fastllm；已恢复 fix/request-phase-heartbeat-20261020。文档更新前 HEAD 79be40b7，后续只有交接文档提交，实际最终 HEAD 读取 git log 和 logs/master-baseline-20261020T033751530535Z/DOCS-COMMIT-RECEIPT.json。
- 当前修复产品代码 03a74c9a929e5d1a1b5de1725a16cfde8db00492。请求每秒 phase_status 保留；默认启动加载/warmup 每秒输出已关；user 是共同 debug/raw 的严格显示投影，不独立计时/计数/推算。
- master 未改，仍是 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d（2026-10-20 07:37:57 +08），上一提交 b6afe3cf；两次都只有文档。最近 master 产品代码 3add7de1（10-19 23:48:54 +08），落实 P-State 默认和 SSD 用户显式目录。Git fsck 完整性通过，master 产品源码相对 3add7de1 无差异，旧库 SHA 一致；但 57 项历史 evidence/ple-ssd-20261001/ 跟踪删除仍缺失，不可说整个项目从未受损，禁止恢复/删除/暂存。
- master 不含修复分支 0c97b019/1123e040/03a74c9a 的请求心跳改动。两份库用途不同，不能把 master 基准当最新请求心跳库。

**已完成的新 master 基准：**
- /mnt/nvme/LLM/0925/build/master-baseline-20261020T033751530535Z
- 库 tools/ftllm/libfastllm_tools.so SHA256：
  f7abab0ea103b8776baf0d2c1d645a140c76c74600e063ddf4decf278ca8524b
- 收据 /mnt/nvme/LLM/0925/logs/master-baseline-20261020T033751530535Z/FINAL-BASELINE.json。
- 03:43:24 UTC（11:43:24 +08）已完成，原 worker PID869290 已退出，已恢复修复分支。显式 SM75、后台 make -j36 fastllm_tools，退出0、Built target、error行0、编译器峰值68；181个打包文件相同、ldd通过、实际仅SM75、CPU native能力0x1c。
- CPU66项：0失败/0错误/**1跳过**。跳过 NativeRawT0Test.test_actual_native_emitter_retains_user_debug_diagnostics，未提供生产事件探针。不得写成零跳过或全原生事件验收。
- 初次 build/master-baseline-20261020T033618432175Z 是失败证据：66项同样无失败但有skip，harness误将skip判失败，未配置/编译。修正的是logs中的harness，未改产品；失败与第二批CPU重复记录全保留。
- 当前源码回修复分支，**不要直接 make 冻结 master 目录**，否则会由其 CMake 绝对源路径混入修复代码。
- 模型启动0、GPU请求0、deployment_verified=false；只证明CPU/构建/静态产物范围。**不能保证当前64GiB缓存上可正常部署，真实模型基准尚未由用户验证。**

其余冻结库：
- 历史 master：build/master-release-20261019T232533615525Z，SHA518076d2d8cf3d74947bae1631bde89fad0f13e7ffc5fdf6ffffc48c675fb482。
- 最新请求心跳修复：build/inference-only-heartbeat-20261020T024449387374Z，SHA705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3，历史77项CPU通过/165文件；实际启动失败、推理未验收。
- 新旧master库SHA不同，本轮没有做逐字节可复现构建/差异归因，不能说二进制一致。

未解决的真实风险：
- SSD/20261019/v4/control.log 是权威缓存对象数据，68973019136B（64.236GiB），不是可删除文本日志。此轮仅stat，禁止整读、截断、清空或生产Open/RebuildIndex探查。
- master同样存在 RebuildIndexBareLocked -> ReadWholeFile 整文件载入的无界内存缺陷。当前catalog的initialized/catalog_schema/log_bytes是否触发该分支尚未核实；SQLite WAL不能忽略。没有分配栈/有界CPU复现/修复，不能称所有启动根因已闭环。
- 首次PID563449内核OOM已证；另次PID664807真实阶段warmup:runtime_buffers/RSS暴涨。旧代理02:46:27UTC的-j36构建与该次启动重叠，影响未量化，不能掩盖。旧vision_encode_end后推理卡死仍未解决，不能说同因。
- 原始证据索引见两份交接，不重复拒绝过的perf路径，不改sysctl/驱动。
- B21物理SSD20K目标未达、全局无性能退化未证明，不自动恢复性能探索。

用户选择“核查master并建立新目录基准”的CPU/构建工作已完成；实际模型基准、运行切换或存储修复下一步等用户指定。**GPU启动、warmup和推理实测永远用户进行，禁止拿旧自动部署授权启动。** 先只读给出新收据核对结果，再等用户安排。构建仅build新目录、后台-j36/显式SM75；日志仅logs，实机输入仅测试，启用SSD仅SSD；保护master、旧库、57删除、历史原始证据。用户要命令时给完整直接终端命令、每参数一行，不给只有脚本链接，不自动执行。

本轮响应错误也须保留：核查后迟迟没启动编译、预期skip误判失败造成重跑、完成后未及时反馈；不能用Git校验、后台记录或CPU通过冒充及时交付与真实部署。用户现在只要换AI和完整交接。
