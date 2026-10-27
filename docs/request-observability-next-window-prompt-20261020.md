> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

# 新窗口接续提示词：FastLLM仅推理每秒状态＋启动OOM（2026-10-20）

你接手 `/mnt/nvme/LLM/0925` 的FastLLM工作。**先只读核对，不自动改代码/构建/部署/重启/清缓存或运行任何GPU测试/请求。** 用户已结束上一代理，只要求完整交接，下一步需用户指定。不要重新执行已通过的测试来证明接手。

## 最先读

1. `/mnt/nvme/LLM/0925/fastllm/docs/request-observability-handoff-20261020.md`（最新完整事实、未证项、错误记录、精确证据与权限）。
2. `/mnt/nvme/LLM/0925/fastllm/AGENTS.md`、`LIMITS.md` 最新条目。
3. `AGENT_HANDOFF.md`、`TASK_STATUS.md`、`docs/request-observability-contract-20261016.md` 顶部最新入口。
4. `/mnt/nvme/LLM/0925/EXPERIENCE.md` 2026-10-20全部末尾记录。旧文档“当前/自动部署/全部成功”等是历史，不可覆盖最新边界。

## 当前必须核对

- 唯一源码 `/mnt/nvme/LLM/0925/fastllm`；当前分支 `fix/request-phase-heartbeat-20261020`。**禁止在master改代码**，master必须仍是 `5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d`。
- 产品代码检查点 `03a74c9a929e5d1a1b5de1725a16cfde8db00492`；交接前HEAD978d3858，后续最新HEAD仅文档，自己查git log。不能把文档HEAD当新运行时代码。
- 工作区57项历史跟踪删除 `evidence/ple-ssd-20261001/` 保留，不恢复、不删除、不暂存；无其他未提交代码变化。绝不git reset/clean或丢改动。
- 最新构建 `/mnt/nvme/LLM/0925/build/inference-only-heartbeat-20261020T024449387374Z`，库 `tools/ftllm/libfastllm_tools.so` SHA256 `705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3`。
- 11:03 +08只读快照时无server进程/8080监听；这是时点事实，需再核对，不自动启停。
- 用户SSD目录 `/mnt/nvme/LLM/0925/SSD/20261019` 已有数据。`v4/control.log` 68,973,019,136B（约64.2GiB，真实物理占用），**是权威缓存对象记录，不是可删除文本日志**。
- 快照 `/mnt/nvme/LLM/0925/logs/handoff-inference-20261020T030326904299Z/CURRENT-SNAPSHOT.json`；最终文档提交见同目录收据/当前git log。

## 用户真实要求及已经做了什么

用户只要**推理时**每秒知道请求准备/排队/SSD/图片/预填充/解码在做什么。部署加载与warmup按原样，不要逐秒刷屏。user必须是debug/raw严格子集；事实只在共同底层/Python采集，user不能自己计时/采样/计数/推算/补值，raw不删改/重排，日志无ANSI。

0c97b019实现了独立Python/native请求phase_status，处理取消、复用handle按public ID注销、锁外输出。1123e040是上一代理**误扩展部署每秒输出**；03a74c9a已关闭默认联动（server不传推理模式给startup reporter、startup默认off）。startup代码/细阶段回调仍存在，但不应自动输出；不是整体git revert，也未回退请求优化。

77项联合CPU/产物检查已通过，零失败零跳过；新目录后台SM75/-j36构建成功、165文件与源码一致、库SHA已核对。证据 `logs/inference-only-heartbeat-20261020T024449387374Z/`。**这些不是模型启动/GPU/真实请求验收；用户新版本启动仍失败，OOM和原推理卡死未修好，不得再说“部署好了/可以保证实测”。**

## 启动OOM：已知证据与未证边界

- PID563449在10:13:37被内核global OOM杀死，anon-rss 60,862,836kB，swap耗尽；原始 `logs/warmup-stall-inspect-20261020T021354051262Z/exit-inspect-1.log`。
- PID664807版本曾打印真实阶段 **warmup:runtime_buffers**，其RSS约48GB、可用RAM降至约0.45GB：`logs/user-deploy-20261020T024153610396520Z/raw.log`。最新仅推理版失败日志 `logs/user-deploy-20261020T025324021127163Z/raw.log`。最后max-batch行不等于精确卡点。
- **确定代码缺陷**：`src/utils/disk_prefix_cache.cpp:6775 RebuildIndexBareLocked` 把整个control.log通过 `prefix_v4::ReadWholeFile`读入std::string；`src/utils/disk_prefix_format_v4.cpp:882`实现整读，之后还有payload复制。64.2GiB日志大于整机约62GiB RAM。
- 上述两文件与master差异为空。Open遇initialized空、catalog_schema!=2或log_bytes水位不同等会重建。**当前catalog具体触发条件尚未核实、没有分配栈/CPU复现/修复**，审计已被用户要求中断，不要把强候选写成所有故障根因完全证实。
- 证据 `logs/oom-live-20261020T025850785042Z/`，有源码、空baseline diff、文件物理stat、前/后64KiB原始样本；没有整体读取/修改控制日志。
- SQLite有WAL（约9MB）；immutable会忽略WAL，不可据此误判。生产Open/RebuildIndex会改索引甚至截尾，**不是只读探针**，不能对现有缓存调用。
- 02:46:27 UTC曾启动-j36构建，与PID664807的02:41–02:47启动重叠，可能加重主机内存竞争，影响未量化；不能把混杂数据当完整A/B。首次OOM在它之前，不可混淆。
- 旧推理卡死发生在vision_encode_end后、CPU忙转/GPU0%，证据见完整交接；不是已证明与启动OOM同因。

## 硬性纪律

- GPU实测/推理请求**永远只能用户发起**。新AI不得自动启动服务/探针/请求、重启、回退、清缓存、删目录、复位GPU。用户提过旧版/master基准，但未指定并执行某个回退方案。
- 不新建项目根目录文件夹；源码仅fastllm，构建仅build下全新子目录，日志仅logs，实机输入仅测试，启用缓存仅SSD。构建后台-j36且显式SM75，一目录一构建，禁止覆盖映射库或和高内存启动争资源。
- 每次动作先写logs/actions.jsonl并flush/fsync，失败停；原始证据不覆盖，不事后补造。历史57删除与旧留痕缺口不可隐瞒，不归咎用户。
- 一次收敛最小实现，一批完成可并行不冲突验收；阶段报告/中文本地Git检查点，失败/无进展就报告，用户需拍板的停。不做无关功能/性能扩展。
- SSD路径用户指定；日常DIRECT_IO默认0允许页缓存，开发物理直读仅用户指定1；配额256GiB/v4/checkpoint256/jobs8等已定默认不乱动。当前部署profile L2 off/TP0–3+draft4/FP8 KV/batch8/image2g/gpu ratio0.96。
- 用户要部署命令时，直接完整终端命令、每参数一行，不能给脚本或仅链接。最新原命令 `logs/inference-only-heartbeat-20261020T024449387374Z/DEPLOY-COMMAND.txt`；只是历史可复用文本，当前没有授权自动执行。

## 接手第一步

先记录动作，再只读核对git refs/status、库SHA、进程/8080、控制日志stat与上述原始证据。有差异先报；无差异则向用户简短报告“推理每秒状态实现/CPU/构建已完成，但真实运行未验收，启动OOM未解决；master未改；当前最强线索是大控制日志整体读入，重建触发待核实”。然后由用户决定用哪个旧版/master基准，或授权有界索引恢复修复。不要自动重建、重启原64GiB缓存、运行GPU或清理数据。
