# FastLLM 预填掉点：审查修正方案（2026-10-22）

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **S01 revision2主审结果：仍未放行S02。** 超时保活已通过，但oracle仍漏报Ready时间顺序、重复accepted copy_id、terminal-before-acceptance；RESULT/manifest还有合同缺项。下一步只执行[R3修正提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/R3-REPAIR-PROMPT.md)，文件是唯一交接依据；主审新ALLOW_S02决定之前禁止S02。

> **S01复审修正：** revision1有测试产物但主审发现超时提前释放及oracle漏检，PASS_CPU不成立；S02禁止开始。下一步只按[V2-S01 revision2详细工单](inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)修CPU模型。报告/原始事件/收据必须落盘，文件为唯一交接依据，主审独立文件ALLOW_S02才放行。下方“R1未实现/只有START”是修正前历史，不再代表现状。

> **逐卡派工更新（V2）**：[V2逐卡实施总入口](inference-p0-subplans-v2-20261022.md)，25主线+4可选F5+3补证卡；每卡独立plan/prompt/实现/硬验收/回退/收据。用户一次只派一张，做完就停；当前从V2-S01开始，不自动在同窗口推进全部F1–F5。旧S00–S17与V2编号不能混用，原件保留。本次只拆文档，未执行卡。

> **实施交接更新（2026-10-22 10:29 +08只读核验）**：方案和设计已经先落盘，R0工具修正有6+37项CPU通过收据；**R1/T0仅写过START声明，没有模型测试源码或完成收据，F1–F5原生代码均未开始**。下一位从R1/T0继续，禁止把43项工具测试当作F1所有权/CUDA正确性验证。完整接续见[实施提示词](inference-p0-implementation-next-window-20261022.md)。最新现场/文件SHA/验收链见`logs/p0-implementation-handoff-20261022T022816Z/`，旧09:11 PID只留历史。
> 用户已批准立即修正审查发现的问题。本轮修正文档、探针、离线分析与执行脚本；没有实施原生 F1–F5 优化，没有构建、部署、启停、GPU 测试或模型请求。
> 配套：[当前交接](inference-p0-handoff-20261022.md) · [原生实施设计](inference-p0-implementation-design-20261022.md)。
> 原方案冻结副本：`logs/p0-review-corrections-20261022T013228Z/original-documents/fastllm/docs/inference-p0-fix-plan-20261022.md`。本页替代其中错误结论，原始运行证据不改写。

## 0. 裁决、目标与边界

**旧方案需修改后执行，不能照原伪代码实施。** 已有证据足够纠正错误归因，不需要重做全部调研；F2 唯一分配调用栈、F3 历史物理传输路径、F1/F4 异步联合快照生命周期仍需定点补证或设计验证。文档/脚本修正完成不等于 GPU 性能已修复。

最终目标保持不变：target 预填窗口内物理 GPU5–8 每一秒 kernel busy ≥95%，四张卡分别判定；禁止以平均值或 NVML 趋势替代。预填窗口从第一块 `chunk_begin_ns` 到最后一块 `checkpoint_end_ns`，不包含视觉编码和 decode；视觉编码、decode 另列指标。以第一块 begin 为逐秒锚点，完整秒分母 1 s，尾段按实际时长单列并同样判定，不删首尾。busy 是裁窗后 kernel 区间并集，idle=window−busy。

完整预填块固定 2048，最后不足一块按实际 token 数记录。定位先做能提前复现的 T0；确实依赖 GPU 的定位限 16K/T1。100K 仅最终验收一次；失败回 T0/T1，不直接重复长跑。当前修正授权不包含服务、部署、实机请求或 GPU 实验。

## 1. 经过复算的基线

数据：`logs/p0-nsys-16k-20261022-c/nsys-16k.sqlite` 与同目录 `server.out`；SQLite 只读 `mode=ro&immutable=1`。

| 项 | 审查复算 | 依据/限制 |
|---|---:|---|
| session 单调基准 | 5358056688482 ns | `TARGET_INFO_SESSION_START_TIME.systemClockNs`；epoch 不能直接减日志 monotonic |
| 窗口 | [193886792596, 204001071157) ns，10.114278561 s | 日志 chunk begin / checkpoint end 减 session 单调基准 |
| GPU5 kernel busy | 8.777841832 s | 裁窗并集 |
| GPU5 idle | **1.336436729 s，13.2133668%** | 旧 1.246 s/12.3% 只统计相邻 kernel gap，漏首尾 90.448359 ms |
| 七个大边界 gap | 992.643900 ms | 162.254861 / 381.068006 / 99.775055 / 108.725098 / 100.579137 / 70.616889 / 69.624854 |
| 其他内部 gap >1 ms | 139.659060 ms，24 次 | 最大 54.445463 ms；旧 135.2 ms/22 次无可复现筛选条件 |
| 其他内部 gap ≤1 ms | 113.685410 ms | 不归入上述大 gap |
| 窗首/窗尾 | 15.658174 / 74.790185 ms | 必须计入 idle |
| 七边界下一 kernel 提交延迟 | 0.019015–0.039773 ms | kernel.start−runtime.start；写 0.0 只是舍入，不证明所有依赖都与 device 无关 |

上述五类 idle 互斥相加恰为 1336.436729 ms。七边界主要体现下一 kernel 晚提交；host 在 API 中等待 GPU9、CPU 调度、锁、后台 SSD 与 nsys 扰动尚不能全部排除。

### 1.1 89 次 memcpy 的正确归属

稳态边界 [200212945053,200313524190) ns：89 次 `cudaMemcpy` API 合计 36.484099 ms。80 次是 **device4（物理 GPU9）草稿 KV compact 快照**，每次 524032 B，总 39.98046875 MiB；对应 `qwen3_5.cpp:10914–10932 → Qwen35SnapshotCopyCompactTensor:5235–5293`，5 层×K/V×8 heads，单 head=2047×128×2 B。

这 80 次 API 共 10.201927 ms、DMA 累计 3.388055 ms；另一个 8192 B H2D API 自身等待 22.822444 ms，已涵盖草稿执行等待。**不能把全部 36.5 ms 当 target 快照 D2H，再加草稿 22 ms；两者发生重叠。** `Qwen35SnapshotCopyCaches:5296–5379` 是 target 线性状态复制路径，但给定边界没有证明它贡献旧方案声称的 81 个 512 KiB 热点。

40.5 MiB/36.5 ms=1.163 GB/s 的分子、分母不属于同一批传输，不能作为有效带宽。PCIe3 x16 编码后的理论单向带宽约15.75 GB/s；6 GB/s 只能作为另有实测依据的有效值，不能写成理论。

### 1.2 F2 和 F3 的反证

最大边界 malloc+free=138.416794+125.783043=264.199837 ms，数值成立；十次 `cudaMemcpy2D` 每次实际搬运 **4 MiB D2D（device4、copyKind=8）**，禁止按 API 显示 0.0 ms 推成零字节并删除。该边界主线程同步 API 必须裁窗，不能把前序113 ms同步整段再加入当前gap。

五个20 MiB张量对应五个 target 捕获层 feature，不是五张设备；`qwen3_5.cpp:31269–31281` 已调用 `FastllmCudaMemcpyBetweenDevices`。`cuda/fastllm-cuda.cu:6513–6566` 已探测 peer 并尝试 `cudaMemcpyPeer`，强制 staged/失败/不支持才降级。轨迹中五次 peer API 共0.666481 ms。CUPTI中成对D2H/H2D条目不能独立证明物理经主机搬运200MiB。审查只读驱动查询显示GPU5–9两两PIX、P2P读写OK；这证明能力，不能替代当次调用路径/带宽证据。

### 1.3 100K 与 NVML

100K这一条流完成：89.27 s、101508输入、256输出，`done=true` 且同public request的 `request_finished status=ok`。这不证明输出内容正确或无限生成。50个profile均可跨并发断行恢复；45只是同一行完整。全50块host call均值 target1469.990471 ms、checkpoint51.062543 ms、draft26.397752 ms、split3.624738 ms；尾块1156 token，其余49块2048。旧1874/86/24/4是尾部单块数量级，不能称全程每块。

给定100K `gpu.csv` 是08:10:40–08:16:45，nsys预填在08:27:57附近，不是同窗口；没有证据证明NVML在此系统性高估，更不能断言100K真实利用率一定更低。给定整数逐秒列表均值87.6%，不是87.0%；不同锚点得到不同逐秒值，因此必须冻结前述锚点。

## 2. 状态、内存与持久化合同

线性卷积/循环状态被原地更新（`qwen3_5.cpp:15243–15253、15932–15950`），现有full-attention paged KV不能直接替代，restore分别恢复线性/草稿状态（11118–11174）。151 MiB只是线性状态近似，不是整个snapshot；草稿KV还约39.98 MiB。8×151MiB=1208MiB≈1.267GB；再加草稿后约1528MiB，仍未含对象元数据和在途副本。

`MAX_RECORDS=8`（5090）、`MAX_PER_REQUEST=4`（5086）只限制快照容器，不限制SSD队列强引用、pinned staging、shadow与并发任务；不得当作进程内存硬上限。每卡剩余显存按当轮实测，禁止用“0.96”等同固定余量；旧14.4GiB/16GiB与约1.9GiB表述还混用了MiB/GiB。

禁止把 `cudaHostAlloc` 切片直接赋给普通 `Data.cpuData`：`fastllm.cpp:2318–2323、2549–2554` 用 `delete[]`；`CopyFrom`还会释放/改写目标。`ClearTensorParallelLayout:2584–2589`仅清元数据，本身不释放。每generation必须有独立不可变owner/lease；单arena循环覆写会污染保留的跨请求快照。

异步worker必须有有界队列、显式失败状态和独立开关；不得沿用 `basellm.cpp:782–785` 的best-effort吞异常策略处理GPU状态。join必须覆盖abort、snapshot gate早退、restore、remove、flush和析构，不挂在“下一次成功记录快照”条件上。详见实施设计。

## 3. F1–F6 修正后的内容和前置条件

| 项 | 可实施方向 | 必须先满足 | 当前状态 |
|---|---|---|---|
| F1a | 先针对GPU9 compact-copy，保留head/stride语义；有界pinned staging逐片async入队，一次完成等待后复制至每条snapshot自有普通CPU存储 | producer→copy依赖、正确释放、generation隔离、复制字节/哈希与回放；这不是“一次大DMA” | 原生未实现，无8–10ms承诺 |
| F1b | 单独阶段：target与draft同generation影子冻结，后台D2H后联合ready/发布 | 完整slot/event/队列/请求收尾设计及T0所有权证明；补GPU9、pinned、SSD强引用预算 | 原生未实现，无2ms承诺 |
| F2 | 定位GPU9 draft KV容量扩张，保留有效4MiB旧KV搬运；再选择有界容量复用/提前准备 | `qwen3_5.cpp:698–743`与`fastllm.cpp:2457–2489`几何强匹配，但唯一栈归属尚待确认 | 不再归因host arena |
| F3 | 先核实已有peer/staged真实路径与强制staged环境，再决定是否优化 | 5个feature的设备/bytes/peer结果/耗时；投影前移须单独证明数值语义 | 禁止重复实现已有peer逻辑冒充修复 |
| F4 | 与F1b联合checkpoint设计；输入owner在完成前存活，draft generation串行，锁序明确 | checkpoint要求draft.committedTokens==currentLen（10907–10912）；仅decode前join不够 | 不允许直接把37110丢线程 |
| F5 | 默认不变；若产品另批降频，新增独立per-request门控 | 当前10858用pageLen门控；把INTERVAL_PAGES16→32且chunk2048不变，不会减半快照 | 删除纯参数收益承诺 |
| F6 | 修HTTP/SSE错误识别、明确deadline和取消原因、异常收据/非零退出、原始事件与输入SHA、排他输出 | 无GPU T0覆盖心跳、error+[DONE]、断流、超时和成功 | 本轮修脚本，不称GPU修复 |

F2容量强匹配：allocationUnit=520，首块2048容量2080，第二次累计4096需4160；五层K/V=十组4MiB扩容搬运，随后compact至2047，2047+2048=4095≤4160，不再扩容。此推导解释触发条件，但不得替代唯一调用栈证据；提前分配也必须分别记启动成本与请求成本。

## 4. 执行阶段、硬判据与失败动作

任何实机阶段先明确T0能否复现、变量/输入SHA/请求上限/上下文上限/日志路径/停止条件；服务/部署/模型请求/GPU实验另获当轮明确授权。每步先写actions并fsync，失败停止；不得同时改F1a和F2做归因。

| 阶段 | 工作 | 可复现硬判据 | 失败动作 |
|---|---|---|---|
| R0 | 本轮文档与工具纠错，CPU测试+旧证据离线复算 | union idle13.2133668%、7边界992.643900ms、50profiles；probe error/timeout非零；历史产物不覆盖 | 保留失败原文并修工具，不启动GPU |
| R1 | F2归属与F1a所有权/依赖T0 | 同generation字节与布局一致、无别名/错误释放、释放余额0、队列与峰值受硬上限 | 不进入原生优化 |
| R2 | 仅F1a原生实现及批准后的16K验证 | 快照字节/设备分项；正确性矩阵全过；报告改善或无改善，不预填收益数字 | 回独立开关/旧包；不叠F2 |
| R3 | F2独立容量策略与验证 | 10次扩容归属确认；有效KV哈希一致；稳定分配次数下降且峰值不超过批准预算 | 回退该单项 |
| R4 | F1b，再单独F3，再单独F4 | 每项独立T0及16K；7边界/逐秒/事件依赖和多请求收尾分别可证 | 哪项失败退哪项，禁止用总时间掩盖 |
| R5 | 唯一100K最终验收 | GPU5–8每个完整秒及尾段busy≥95%；正确性与收尾全通过 | 明确失败，回T0/T1；不直接再跑100K |

诊断阶段附加目标可记录idle≤8%、compact-copy关键路径≤10ms、最大边界gap≤100ms，但它们不是≥95%最终门槛的替代；若采用为阶段门槛，测量应固定同窗口/同设备/同generation，DMA与API耗时分列。原P1约8%与handoff要求<2%的冲突已撤销，实施前按单变量分项实测收敛，不用未经验证的预计值作硬收据。

## 5. 正确性与兼容验证矩阵

1. T0所有权：至少8个不同generation/内容，慢消费者、队列满、异常、abort、早退、restore和析构均不复写旧快照、不漏join、不越界释放；Data拷贝/释放保持原有契约。
2. 批准后缓存回放：冻结输入/采样参数/seed，比较cold与cached逐token及必要logits/状态hash；`cached_tokens>0`只能证明复用计数，不能单独证明内容正确。原始SSE/输出留存。
3. 中途abort：区分有效已完成前缀可以复用与未完成状态禁止发布；下一请求、worker pending=0、native closed/资源释放均有证据。
4. restore/L2/SSD/flush：覆盖冷恢复初始化、prefill相对恢复点边界、页回收、SSD durable/error及强引用释放；durable49不是“内存恰好49条快照”的证明。
5. decode/视觉/文本/多请求：除图文16K还需文本路径、首次decode、EOS/commitEndsRequest、proposal一致性、warmup和max_batch8；测试范围不足时写未验证，不推作生产验收。

## 6. 未决证据与遗漏面

- target段内139.659ms/24次及主线程API外65.999450ms仍需CPU/锁/调度/后台因果证据；最大54.445ms也是晚提交，不列“不可消除”。
- 首target1198.998437−第四target1109.353813=89.644624ms，只是两块差异，未隔离冷启动与长度，暂不归因。
- NCCL Broadcast首块9.808013ms，其他1.855758–2.424235ms，已计busy；不能把20–26ms写成idle结构残余。
- nsys启动395s与普通135s不是受控性能开销A/B；Python to_thread/GIL/API、SM75/FP8 target空洞、主机带宽/四卡并行、并发8、P2P物理路径均未完成因果核验。

## 7. 构建与留痕

本轮不构建。后续仅在`/mnt/nvme/LLM/0925/build/<全新命名目录>`，显式SM75、`--parallel 30`、同目录单构建。构建前确认现有make/cmake/nvcc及目录占用，完整命令/分支/HEAD/环境/输出路径先actions fsync；保存并发和系统负载，结束记录真实退出码、`[100%] Built target fastllm_tools`、error计数、CMakeCache与SO全SHA。详见交接§6，禁止直接照抄含尖括号的占位路径。

日志统一logs，实机输入只从测试且先记路径/大小/mtime/SHA/解析/范围，SSD只进SSD。日志/SQLite/JSON原始运行证据禁止覆盖；旧脚本修改前副本和SHA存入本轮RUN。

## 8. 回退

保留`build/async-publish-20261022T0730Z/production`全SHA `632872ac2b263897d68cef7d02943ba9b50ca54a6d1057a1d45c3db9790b952f`与`build/quiet-idle-20261021T2225Z/production`全SHA `26bd43c2ac5c7ee029a80032b95eb85f4ff9fe0be8616e33e4ce56b0e0ec3eac`，不覆盖。

`FASTLLM_ASYNC_L1_PUBLISH=0`只关闭现有trie后台发布，不关闭未来F1/F4；每项须独立开关、停止接收/完成在途任务/清理后再换包。env不是运行时热切。停服务只对核实过的PID发一次SIGTERM，等drain，不补宽匹配信号。当前没有≤5分钟回退保证：文档等待上限300s加普通ready135s可达435s；须记录实际停收、drain、退出、ready时间，不能降低安全检查赶时间。

## 9. 实施入口

本次交接确定的停点：R0已完成；R1/T0未实现/未运行（只有`IMPLEMENTATION-R1-T0-START.json`）；R2/F1a及后续均未开始。`PLAN-CORRECTION-CHECKPOINT-r3.json`证明先修方案再实施的顺序，该收据的SHA只对应10:16冻结版，本次更新后的SHA以最新交接manifest为准，禁止覆盖旧收据。

| 方案阶段 | 设计阶段 | 真实状态/下一动作 |
|---|---|---|
| R0 | 文档/工具基线 | 已完成：分析器6项、probe/执行guard37项CPU通过；当前脚本SHA与原收据一致，本次未重复跑 |
| R1/T0 | D0及D1前置所有权模型 | 未实现/未运行；先实现8generation、有界lease、producer/copy依赖、异常/abort/restore/shutdown故障模型，验证后写独立收据 |
| R2 | D1/F1a | 未开始；R1通过后只改GPU9 compact-copy，逐head async+一次join+pinned staging后复制至普通Data；新开关默认off |
| R3 | D2/F2 | 未开始；归属补证后单独容量策略，保留10×4MiB有效KV搬运，不能与F1a混改 |
| R4 | D3/F1b→D4/F3→D5/F4 | 未开始；完整联合checkpoint、峰值、page lease与生命周期合同后单项推进 |
| R5 | 最终验收 | 未开始；另获实机运行授权、全部短验证通过才做唯一100K |

用户已要求“先修正方案并落盘，然后开始实施”，并指定其他AI接手实施；接收实施提示词即进入源码/CPU阶段，不重新要求批准已经授权的源码修正。首步仍只读核对现场并建立自己的新RUN；生产、测试服务启停/部署/模型请求/GPU实验不因这份提示或旧运行授权自动获准。当前窗口按用户要求只完成文档交接，不继续原生实现。

先读[实施设计](inference-p0-implementation-design-20261022.md)，完成R0/R1后才能进入相应原生修改；[操作手册](../../logs/deploy-20261022/README.md)只提供执行入口，不授予生产/GPU权限。本轮所有修正与CPU验证原始记录在`logs/p0-review-corrections-20261022T013228Z/`。

## 10. 产品决策默认值

snapshot interval现值保持16、chunk2048不变；不擅自选择降低复用粒度。影子槽数量不是内存批准：先有含GPU9/并发/队列的上限再决定。P2P保留既有peer/fallback，不宣称新增路径。最终目标仍每秒≥95%，未经实测不报改后数字。
