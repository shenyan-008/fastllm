> **2026-10-25 当前PAUSED转向：** 唯一当前交接为[项目根 AGENT_HANDOFF.md](../../AGENT_HANDOFF.md)，同级NEXT_WINDOW_PROMPT要求先只读接手。最新批准仅文档，不启动实验、测试、构建、GPU、HTTP或服务操作；旧heartbeat、旧gate/批准不解除暂停。本文件下方原文完整保留，旧“当前/唯一/可继续”只按原日期解释，B21旧指标不等于当前S04验收。全部错误/原因/成果/最小纠正从该入口醒目链接；技术方案仍是原S04唯一v2，不新建第二方案。

---

> **最新补证主审门禁**：S03已由真实0/0执行与30/30 CPU正式接受；runner A=0/B=1修复接受，旧包不再重测。S04尚缺五项观测并存在oracle漏判，不能授权即跑。原执行AI在同一会话按[限定连续观测工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-supp-main-review-20261022T144307Z-073a9780/OBSERVABILITY-CONTINUOUS-WORK-ORDER.md)完成本功能最小观测→CPU负例→源变更后SM75增量/CPU→新计划，不逐卡等主审；该范围早已授权。实际GPU/服务/模型/SSD/生产仍未授权。文件与SHA是唯一交接依据，下方旧阶段横幅保留历史。

> **最新 R3 主审续接（覆盖下方旧阶段状态）**：S02-R3 源码/CPU协议范围接受；已核最终SM75包与30/30 CPU原始输出。S03仅补真实执行before/after/exit，S04修runner开关传递与具体计划，原子AI在同一会话按[续接工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-main-review-20261022T134040Z-087d914f/CONTINUE-WORK-ORDER.md)连续完成，不逐项等主审。原runner会剥掉FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC，须CPU检查effective env off/on。GPU/服务/模型/SSD运行仍未授权；文件与SHA为唯一交接依据。

> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

# FastLLM P0 当前交接：审查已纠错，性能未修复验收（2026-10-22）

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **S01 revision2主审结果：仍未放行S02。** 超时保活已通过，但oracle仍漏报Ready时间顺序、重复accepted copy_id、terminal-before-acceptance；RESULT/manifest还有合同缺项。下一步只执行[R3修正提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/R3-REPAIR-PROMPT.md)，文件是唯一交接依据；主审新ALLOW_S02决定之前禁止S02。

> **S01复审修正：** revision1有测试产物但主审发现超时提前释放及oracle漏检，PASS_CPU不成立；S02禁止开始。下一步只按[V2-S01 revision2详细工单](inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)修CPU模型。报告/原始事件/收据必须落盘，文件为唯一交接依据，主审独立文件ALLOW_S02才放行。下方“R1未实现/只有START”是修正前历史，不再代表现状。

> **逐卡派工更新（V2）**：[V2逐卡实施总入口](inference-p0-subplans-v2-20261022.md)，25主线+4可选F5+3补证卡；每卡独立plan/prompt/实现/硬验收/回退/收据。用户一次只派一张，做完就停；当前从V2-S01开始，不自动在同窗口推进全部F1–F5。旧S00–S17与V2编号不能混用，原件保留。本次只拆文档，未执行卡。

> **实施交接更新（2026-10-22 10:29 +08只读核验）**：方案和设计已经先落盘，R0工具修正有6+37项CPU通过收据；**R1/T0仅写过START声明，没有模型测试源码或完成收据，F1–F5原生代码均未开始**。下一位从R1/T0继续，禁止把43项工具测试当作F1所有权/CUDA正确性验证。完整接续见[实施提示词](inference-p0-implementation-next-window-20261022.md)。最新现场/文件SHA/验收链见`logs/p0-implementation-handoff-20261022T022816Z/`，旧09:11 PID只留历史。

> 本文件覆盖旧08:45交接中的错误数字与归因。原文及SHA保存在`logs/p0-review-corrections-20261022T013228Z/original-documents/`；原始运行日志、nsys、SQLite、probe JSON未改写。
> 本轮用户授权“批准立刻马上修正”；落实为文档、探针、离线分析、复现/执行脚本纠错与CPU验证。原生CUDA/C++优化尚未实施，未构建、未部署、未启停、未发模型请求、未运行GPU测试。

## 0. 文档地图

| 对象 | 用途 |
|---|---|
| [修正方案](inference-p0-fix-plan-20261022.md) | F1–F6正确证据、R0–R5阶段、判据、内存/回退/正确性边界 |
| [原生实施设计](inference-p0-implementation-design-20261022.md) | owner/generation/stream/event/队列/联合checkpoint和F2/F3待证项 |
| [完整实施提示词](inference-p0-implementation-next-window-20261022.md) | 下一AI的literal命令、停点、43项工具验证边界、R1→F1a与运行权限 |
| [接续提示词](inference-p0-next-window-prompt-20261022b.md) | 下一窗口的顺序与授权边界 |
| [审查提示词](inference-p0-review-prompt-20261022.md) / [清单](inference-p0-review-checklist-20261022.md) | 审查纪律与完整七块格式 |
| [工具/操作手册](../../logs/deploy-20261022/README.md) | 探针、只读分析、未来执行入口与停止检查 |
| [本轮完整审查报告](../../logs/p0-review-corrections-20261022T013228Z/review-report.md) | C1–C12、12数字、F1–F6×10、20遗漏面、流程六项、证伪实验 |

旧20261021交接、旧08:05 next-window、旧AGENT_HANDOFF横幅均为历史，不作为现场或启停授权。

## 1. 当前结论

**旧方案需修改后执行；已纠正依据不等于性能已修复。** 16K按约定完整窗口GPU5 idle是13.2133668%，旧12.3%漏窗口首尾90.448359ms。七个大边界992.643900ms，另有段内空档与首尾，禁止写“全部在边界”。七边界下一kernel晚提交成立，但host等待GPU9/锁/CPU调度/后台活动等上游原因没有全部排除。

稳态80片D2H属于GPU9草稿KV compact快照，不是GPU5的81片线性状态。F2十次2D各4MiB，不是零字节；F3代码和轨迹已经存在peer调用。F1所有权/异步联合checkpoint需要按修正设计实现；不再接受旧36.5→8ms、F2→0、F5纯参数减半等未经验证的收益。

## 2. 现场：只认带时间的采样，不写“当前已停止”

### 2.0 最新实施交接采样：2026-10-22 10:29:57+08

本次只读收据：`logs/p0-implementation-handoff-20261022T022816Z/LIVE-SNAPSHOT.json`，`created_utc=2026-10-22T02:29:57.802089+00:00`。8080监听 **PID199343**；CVD0,1,2,3,4、draft逻辑4、ASYNC_L1_PUBLISH=1、debug，实际maps库是async-publish包，全SHA632872ac2b263897d68cef7d02943ba9b50ca54a6d1057a1d45c3db9790b952f。18081无监听。GPU0–4显存为15733/15679/15679/15679/5421MiB，5–9均0。与旧PID166493的变化原因未调查，不能归责本窗口；本窗口未发启停信号。

Git分支/HEAD/master仍为feat/inference-per-second-status-20261020 / a9885d6f0ca2b3ae01c4726c805c988815f97b9d / 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d。文档更新前status71项=57D+8M+6??；此后继续改文档会改变数量，最终状态见本次manifest，不冻结为恒定计数。57项删除与原有五个原生未提交文件均保留；六个原生文件SHA与审查结束一致，Qwen源码无本轮优化diff。

这是带时间采样，下一AI必须重新核对，不能用PID199343直接停服务。当前生产每target卡只剩约651–705MiB，旧“约1.9GiB余量”不能用于批准新增显存；GPU5–9空闲也不自动授予实机运行权限。

### 2.1 审查采样

2026-10-22 09:11:46+08的只读宿主机采样：8080监听PID166493，完整命令是ftllm.cli server/Qwen3.8-27B-FP8，CVD=0,1,2,3,4、draft=4、ASYNC_L1_PUBLISH=1，加载库全SHA为`632872ac2b263897d68cef7d02943ba9b50ca54a6d1057a1d45c3db9790b952f`。GPU0–4显存约14465/14355/14355/14355/4927MiB；GPU5–9为0、18081未监听。这是当时快照，不是后续停服PID依据；每次动作前重新核验。

旧08:45“生产未运行、十卡0MiB”已经过期，不能用于自动拉起。核验时若受限namespace看不到端口/PID，不能据此判宿主机无服务；按当轮权限执行只读核对，禁止把某个历史sandbox状态写成恒定事实。

分支`feat/inference-per-second-status-20261020`、HEAD`a9885d6f0ca2b3ae01c4726c805c988815f97b9d`、master`5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d`在审查时吻合。审查开始status为69项=57D+7M+5??，不是旧62；修正文档后工作区数量还会变化。57项历史删除不reset/clean/stash，已有5个原生源码修改保持不动。每次接手重查branch/HEAD/master/status。

### 2.2 构建产物

| 路径 | 全SHA256 | 限制 |
|---|---|---|
| `build/async-publish-20261022T0730Z/production/tools/ftllm/libfastllm_tools.so` | `632872ac2b263897d68cef7d02943ba9b50ca54a6d1057a1d45c3db9790b952f` | 171833576B；旧100K/nsys用包；不代表F1–F5已实现 |
| `build/quiet-idle-20261021T2225Z/production/tools/ftllm/libfastllm_tools.so` | `26bd43c2ac5c7ee029a80032b95eb85f4ff9fe0be8616e33e4ce56b0e0ec3eac` | 回退备选；不是当前生产包的推定 |

CMakeCache均显式SM75。单纯包存在/构建/CPU通过不构成新优化实机验收。

## 3. 原始证据与可复算结果

### 3.1 16K nsys

原始目录`logs/p0-nsys-16k-20261022-c/`，SQLite/`.nsys-rep`/`server.out`均保留。逻辑device0–3映射物理GPU5–8，device4映射GPU9；target预填kernel名称、gridY=16和计数，加启动映射与源码支持角色分配。GPU9执行草稿materialize，不说“GPU9完全不做prefill”。

```
session systemClockNs = 5358056688482
window a = 5551943481078 - systemClockNs = 193886792596 ns
window b = 5562057759639 - systemClockNs = 204001071157 ns
window = 10.114278561 s
GPU5 union busy = 8.777841832 s
idle = 1.336436729 s = 13.2133668%
```

idle互斥拆分：七边界992.643900ms + 其他>1ms gap139.659060ms（24次）+其他≤1ms gap113.685410ms+窗首15.658174ms+窗尾74.790185ms。七边界提交延迟0.019–0.040ms，0.0只是舍入。

稳态gap的89 memcpy API=36.484099ms，其中80个device4 D2H共39.98046875MiB、API10.201927ms、DMA3.388055ms；另8192B H2D API等待22.822444ms，不能再加一次同期草稿执行时间。target复制与draft复制必须分项。

最大gap381.068006ms，主线程互斥账本：malloc/free264.199837 + memcpy40.005803 + 裁窗sync8.324009 + 其他runtime2.538907 + API外65.999450ms。旧121.6ms同步混入了gap前的API，删除该归因；API外时间未唯一归因。十个4MiB D2D必须保留。F2扩容候选与F3现有peer逻辑见方案§3。

NCCL Broadcast首块9.808013ms、其他1.855758–2.424235ms，均在kernel busy内，不是idle残余；target内139.659ms和约89.645ms首块差异未证“不可消除”。

### 3.2 100K

目录`logs/p0-100k-20261022-b/`；`100k-c-probe.json`=89.27s、done=true、prompt_tokens101508/completion_tokens256，与`server.out`同public request `request_finished status=ok output_tokens=256`互证。单有[DONE]不等成功：API错误路径也会发[DONE]，旧probe不能识别此反例；本轮修其收据。

50个profile可跨断行恢复，49块2048+尾1156；45是同一行完整数。全50块host call均值target1469.990471ms/checkpoint51.062543ms/draft26.397752ms/split3.624738ms。旧1874/86/24/4来自尾部单块，不称全程逐块比例。

普通启动到ready历史135s，SIGTERM后drain历史72s/durable49，不据等待就判死锁；nsys启动395s不能在未控配置时直接解释成profiling开销。100K gpu.csv 08:10:40–08:16:45与16K nsys预填08:27:57不重合，撤回“同窗口NVML系统性偏高”的断言。

### 3.3 旧90.75秒取消机制

旧`queue_probe.py`固定18081，在每行后比较timeout90并主动break；T0的`repro_server.py`用同类SSE/heartbeat1s/18081，`repro.log`进入3.096s→Cancel5.100s，差2.004s；`repro-probe.json`2.077s/done=false，支持客户端退出触发服务端cancel的机制。旧`repro_harness.py`曾监听18099，与探针18081冲突，失败记录保留；不要把失败harness原样当成功配方。

## 4. 修正范围与原生待办

### 4.1 真实完成状态与精确停点

| 范围 | 状态 | 原始收据 |
|---|---|---|
| 审查七块/全部清单 | 已落盘；12结论、12数字、60问题、20遗漏、6流程 | `logs/p0-review-corrections-20261022T013228Z/review-report.md` |
| 先修方案再实施 | 10:16:30+08检查点成功；旧SHA是该时点快照 | 同目录`PLAN-CORRECTION-CHECKPOINT-r3.json` |
| 分析器 | 6 CPU通过；13.213366835%/七边界992.643900ms/50profile | 同目录`cpu-analysis-receipt.json`、`test_analyze_run_cpu.py`、`reproduce-analysis.sql` |
| probe/执行guard | 最终37 CPU mock通过、0失败0错误，4 Python AST、6 shell语法通过；更早36项阶段另有6个dry-run通过 | 同目录`SCRIPT-VALIDATION-final-r2.json`；不覆盖早期失败/旧final |
| 当前脚本/证据未漂移 | 当前15项SHA与通过收据相符，本次文档任务未重复跑测试 | 本次目录`EXISTING-VALIDATION-VERIFIED.json` |
| R1/T0所有权/调度模型 | **未实现、未运行、无通过收据** | 旧`IMPLEMENTATION-R1-T0-START.json`只有阶段声明，委派容量失败后没有测试产出 |
| F1a/F1b/F2/F3/F4/F5 | 原生优化均未开始；没有新SO/新构建 | 本次`LIVE-SNAPSHOT.json`原生SHA；下文五个原native改动是接手前已有async metadata改动 |
| GPU/实机/生产验收 | 新优化未做、未通过；生产既有服务仍运行 | 不从CPU/ready/HTTP200推定性能正确性 |

**下一步从R1/T0继续，不重做已完成R0，也不跳到CUDA大改。** R1先证8generation不可变owner、正确deleter、lease/队列硬上限、producer/copy完成后复用、错误/abort/restore/shutdown安全收尾；CPU模型通过不能冒充CUDA流序证明。然后R2/D1只实施F1a，默认off，禁止并改F2。具体任务与 literal命令见[完整实施提示词](inference-p0-implementation-next-window-20261022.md)。

### 4.2 失败与历史收据不可误读

审查只读阶段未补造actions；用户批准修正后才建`p0-review-corrections-20261022T013228Z`。旧checkpoint第一次因文本锚点失败，第二次因漏import os导致fsync前退出，均失败且保留；只认r3的exit0。probe/guard初轮pidfd夹具失败和后续37项通过分开保存，不能删失败。此次交接bootstrap第一次用错runner时间戳，命令未执行；错误原文/exit2以`bootstrap-path-failure.json`保留并明确是事后观察到的失败，不伪装成前置动作记录。修正后所有读取/备份/修改/验证均通过本次audit_exec实时留痕。


本轮纠正方案、入口、探针、分析及执行脚本，并做CPU验证；验证收据在本轮RUN，不回填旧动作。原生F1–F5未动，无新SO、无改后GPU数字。下一步先完成方案R1/T0及实施设计中的未决归属/生命周期合同，再单项修改原生代码；禁止按旧方案并做F1a+F2后用总时间归因。

## 5. 输入与正确性合同

| 输入 | 大小B | SHA256 |
|---|---:|---|
| `测试/master-anchor-mm-20261021T2000Z/16k/request-16k-image3.json` | 2525498 | `0e3fb7ebab627768d81c72e8945f01985bae05b2817540c2284d105100227253` |
| `测试/p0-fix-100k/request-100k.json` | 2896516 | `74f0518e609f2113a3ca227343abc67c68b60050462e95a1d0ce2a37b40b553e` |

100K含测试/3.png与prompt.txt的历史gbk前147031字符。后续每次实际输入都重新记录路径、大小、mtime、SHA、解析/范围，不以本表替代前置收据。实机输入只从测试，临时fixture仅用于不发请求的CPU测试并标明synthetic。

正确性必须包含冷/命中逐token（固定采样）、abort有效前缀与禁止半成品发布、restore/L2/flush、warmup、文本与图文、decode/proposal和并发8，详见方案§5。cached_tokens>0或done=true都不能替代内容正确性。

## 6. 部署、停止与构建入口

操作入口统一见[工具手册](../../logs/deploy-20261022/README.md)。先`--help`核对参数，未来执行必须获得对应服务/GPU/请求授权；命令提供不代表已经执行或获准。禁止直接跑旧`logs/final-deploy-20261021/DEPLOY-*.sh`（旧9ec03805路径）。

生产0–4/8080由用户维护，不据本页启停。测试5–9/18081也必须核实无现有服务。停止流程只用18081：监听PID+完整ftllm/model命令+CVD5–9三重一致，再校验与本RUN绑定的启动身份和时间；先打印/落盘PID，只发一次SIGTERM，等待退出并记录drain，超时非零退出，不补宽匹配信号。8080检查绝不用于停18081。

后续获准构建时采用以下配置，先生成全新命名BUILD、记录完整命令/fsync，再执行；本轮未运行：

```bash
# BUILD必须是 /mnt/nvme/LLM/0925/build 下不存在的新命名目录，不使用字面尖括号占位符
cmake -S /mnt/nvme/LLM/0925/fastllm -B "$BUILD/production"   -DCMAKE_CUDA_ARCHITECTURES=75 -DCUDA_ARCH=75 -DUSE_CUDA=ON -DUSE_NUMAS=ON   -DUSE_ROCM=OFF -DUSE_TFACC=OFF -DUSE_MMAP=OFF -DUSE_SENTENCEPIECE=OFF -DPY_API=OFF   -DBUILD_CLI=OFF -DUNIT_TEST=OFF -DFASTLLM_DIAGNOSTIC_SYMBOLS=ON   -DCMAKE_CUDA_COMPILER=/usr/local/cuda-13.4/bin/nvcc   -DSQLite3_INCLUDE_DIR=/home/sy/miniconda3/include -DSQLite3_LIBRARY=/home/sy/miniconda3/lib/libsqlite3.so
cmake --build "$BUILD/production" --parallel 30 --target fastllm_tools
```

先查同目录/系统现有构建；保存日志、真实退出码、job30与负载快照、完成标志/error数、cache和SHA。管道启用pipefail并保存真实服务/分析退出码。所有运行时终端/日志英文，保留输入和模型原文；user投影不得冒充raw/debug。

## 7. 禁令与失败处理

分块2048；无GPU依据不报改后收益；不以NVML平均替代逐秒门槛。生产不自动触碰，停止仅精确PID/SIGTERM/三确认，不pgrep宽匹配杀进程。构建只build新目录、日志只logs、实机输入只测试、缓存只SSD，先actions fsync后动作，记录失败即停止。

任何定位先判能否T0/T1；100K最终一次，失败回T0/T1。完整模式/输入/包/clock/窗口/尾段分母冻结；失败、中断、超时和done=false均保留原始记录。已有原始SQLite/rep/server/probe输出不覆盖。

## 8. 数据与本轮修正索引

- 历史16K：`logs/p0-nsys-16k-20261022-c/`。
- 历史100K：`logs/p0-100k-20261022-b/`。
- 历史取消T0：`logs/p0-cancel-20261022-b/`。
- 本轮：`logs/p0-review-corrections-20261022T013228Z/`；actions前置fsync、原脚本/文档副本与SHA、CPU输出、离线receipt、完整review报告。历史动作不补记。

## 9. 最短复核路径

先只读核对branch/HEAD/master/status与宿主机端口/显存/包SHA，不把旧PID当当前。R0已完成，先读并核对现有6+37项收据与当前脚本SHA；只有工具变动/证据漂移/新疑点才重复离线复算。当前实施停点为未完成的R1/T0，完成后单项F1a；不得重新调用历史run_nsys覆盖证据。

未来另批16K+nsys时，使用参数化入口、新排他RUN/SSD/tag：一个受控服务进程和独立probe步骤，明确ready超时、异常退出、SIGTERM身份校验、export的新路径和真实退出码。不要在同shell前台启动后紧接不可达probe，也不要使用nsys强制覆盖旧.rep/SQLite。100K不用于定位；最终一次验收失败回T0/T1。

## 10. 本次交接新增凭据与复现命令

本次RUN：`logs/p0-implementation-handoff-20261022T022816Z/`，含更新前逐文件备份和SHA、LIVE-SNAPSHOT、EXISTING-VALIDATION-VERIFIED、最终HANDOFF-MANIFEST及DOCUMENT-VALIDATION；同目录audit_exec先写logs/actions.jsonl和RUN/actions并fsync再执行。最终manifest以当前文件SHA为准，不能拿旧10:16检查点SHA与已更新文档比较后误判异常。

下一AI把本次audit_exec复制到自己的排他新logs RUN之后再用，新RUN的actions与测试输出和本轮分开。只读复核命令和不触网mock命令、输入全SHA、包全SHA、源码起点、下一阶段DoD都在[完整实施提示词](inference-p0-implementation-next-window-20261022.md)。本次只做交接，不在用户换窗口前偷偷继续原生实施。
