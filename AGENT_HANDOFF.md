> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](docs/master-baseline-handoff-20261020.md) · [新窗口提示](docs/master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 当前接续入口：** [完整交接](docs/request-observability-handoff-20261020.md) · [新窗口提示](docs/request-observability-next-window-prompt-20261020.md)。用户已结束本代理，只做文档交接；不得据旧“自动部署/最新现场”条目执行动作。master未改，运行故障尚未解决。
> **2026-10-25 当前PAUSED转向：** 唯一当前交接为[项目根 AGENT_HANDOFF.md](../AGENT_HANDOFF.md)，同级NEXT_WINDOW_PROMPT要求先只读接手。最新批准仅文档，不启动实验、测试、构建、GPU、HTTP或服务操作；旧heartbeat、旧gate/批准不解除暂停。本文件下方原文完整保留，旧“当前/唯一/可继续”只按原日期解释，B21旧指标不等于当前S04验收。全部错误/原因/成果/最小纠正从该入口醒目链接；技术方案仍是原S04唯一v2，不新建第二方案。

---

> **最新补证主审门禁**：S03已由真实0/0执行与30/30 CPU正式接受；runner A=0/B=1修复接受，旧包不再重测。S04尚缺五项观测并存在oracle漏判，不能授权即跑。原执行AI在同一会话按[限定连续观测工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-supp-main-review-20261022T144307Z-073a9780/OBSERVABILITY-CONTINUOUS-WORK-ORDER.md)完成本功能最小观测→CPU负例→源变更后SM75增量/CPU→新计划，不逐卡等主审；该范围早已授权。实际GPU/服务/模型/SSD/生产仍未授权。文件与SHA是唯一交接依据，下方旧阶段横幅保留历史。

> **最新 R3 主审续接（覆盖下方旧阶段状态）**：S02-R3 源码/CPU协议范围接受；已核最终SM75包与30/30 CPU原始输出。S03仅补真实执行before/after/exit，S04修runner开关传递与具体计划，原子AI在同一会话按[续接工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-main-review-20261022T134040Z-087d914f/CONTINUE-WORK-ORDER.md)连续完成，不逐项等主审。原runner会剥掉FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC，须CPU检查effective env off/on。GPU/服务/模型/SSD运行仍未授权；文件与SHA为唯一交接依据。

> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **最新S01主审门禁：revision2仍未通过，S02禁止开始。** 超时保活已修复，oracle仍漏Ready-before-terminal/重复accepted ID/terminal-before-acceptance；另有RESULT字段与manifest问题。[下一轮限定修正工单](docs/inference-p0-subplans-v2-20261022/S01-REVISION3-WORK-ORDER.md)。本轮只复审/落盘，不实施revision3；交接只认文件与SHA，旧revision1/2工单状态为历史。

> **最新逐卡调度：** [V2逐卡方案与提示词](docs/inference-p0-subplans-v2-20261022.md)；每次只做用户委派的一张，下一步V2-S01。已拆25主线+4可选+3按需卡，含详细实现/验收硬条件/提示词；本次未执行任何原生/构建/GPU卡，旧S00–S17编号不同。

> **当前唯一交接：S01 revision2修正，S02未放行。** [详细工单与固定文件汇报](docs/inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)。落盘文件是主/子AI交接唯一桥梁；聊天和旧自评PASS_CPU不得放行，所有细节见工单/报告合同。

> **2026-10-22 10:29 实施交接，覆盖下面所有旧状态横幅。** [唯一当前交接](docs/inference-p0-handoff-20261022.md) · [完整实施提示词](docs/inference-p0-implementation-next-window-20261022.md) · [方案](docs/inference-p0-fix-plan-20261022.md) · [设计](docs/inference-p0-implementation-design-20261022.md)。已先修方案落盘；工具6+37项CPU通过，R1/T0只有START声明未实现/未跑，原生F1–F5未开始。最新只读8080/PID199343/lib632872ac，GPU5–9空闲，每次重核；无新构建/启停/部署/模型/GPU验收。旧12.3%改完整窗13.2133668%。下方旧时点PID/取消归因/入口不再执行，项目技能、30线程SM75、目录、留痕和观测规则继续有效。

---

以下均为历史记录，不作为当前状态或操作入口。

> **2026-10-22 08:05 最新交接（覆盖本页旧横幅）：** [P0 交接](docs/inference-p0-handoff-20261021.md) §17 · [新窗口提示词](docs/inference-p0-next-window-prompt-20261022.md)。块尾 L1 登记（100K 时 452 ms/块）已移到后台线程（工作区未提交、未部署），16K 实测块尾 ~1 ms；剩余每块 8–10% 空档未归因；100K 两次都在 90.75 s 被服务端取消（未定位）。生产 8080 仍是 quiet-idle（PID 6591 / lib 26bd43c2）；5–9 已停。HEAD 以 git log -1 为准；master 5aeae878，57 项删除未暂存。

> 新AI追问已补齐：[证据问答与45提交静态审计](docs/snapshot-copy-repair-evidence-qa-20261021.md)。含master长输入实际覆盖、采样锁、计时范围、84顺序、未知切换归属和CPU复现源码/命令。

> 最新部署命令与输入已集中：[完整操作附件](docs/snapshot-copy-repair-operations-20261021.md)。含GPU5–9新包、master0–4、全部输入SHA及SSE/监控/构建脚本索引；先本机读取，不再索要已提供内容。

> **2026-10-21 最新换AI交接：未修复验收。** [完整当前交接](docs/snapshot-copy-repair-handoff-20261021.md)。代码84af5260、SM75/-j30新包构建/CPU/静态核验通过，未部署未GPU实测；最新2365文本长停顿未定位。当前运行旧包API36371/8080/GPU0–4，接手实时重核；旧master/5–9进程及监控均为历史。第一步只读核对，不据旧批准启停/部署/发请求。

> **2026-10-21 14:27（+08）状态更新：master 已部署并完成一条 4K 单并发图文实测；feature 计时包 69e2576f 已构建，尚未部署或实测，性能未修复验收。** 当前 API 51097/8080，实测监控已结束。后续开发仍在 `feat/inference-per-second-status-20261020`。详见 [预填充定位与新包状态](docs/prefill-gap-diagnosis-20261021.md)；本文下方旧 PID、未部署和监控横幅仅为历史。

> **2026-10-21 最新构建规则：从下一次新启动构建起，全部构建统一默认 30 线程（`make -j30` / `cmake --build ... --parallel 30`），已启动的构建按原配置继续，不因本次规则变更中断；后续新构建覆盖旧 36 线程及“必须吃满 CPU”要求，避免影响其他项目和服务。显式 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）和固定目录规范保持。本文旧阶段中的 `-j36` 及历史计划仅保留当时记录，不再作为后续执行依据；历史收据不改写。**

> **2026-10-21 master 全新构建完成，尚未部署。** SM75/-j36及静态产物核验通过；按用户最新指令，先展示完整命令，确认后才能部署。保留debug、中文user、SSD/20261020。空转与性能回退仍未闭环。详见 [构建与待审命令](docs/master-rebuild-deploy-review-20261021.md)。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](docs/inference-stall-handoff-20261021.md) · [完整新窗口提示词](docs/inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-21 当前：账本修复版已实际部署，待用户复现验收。** 源码3ae254c1，[修复与证据](docs/cache-ledger-stall-repair-20261021.md)。8080/API139495、中文user139496，库SHA d1a88100…40fb489a；新build/debug-evidence-stall-ledger-repair-20261021-r1/production。原71839卡死现场已存，单次正常SIGINT退出，保留SSD/20261020。新日志logs/user-deploy-stallledger-20261021T010819740837480Z，完整debug/raw/user/diagnostics；监控140878每5秒，至09:39左右只停监控。CPU已复现/修复账本超限重复全表扫，5target所有权/发布/回归通过；当前未代发模型请求，不把startup ready报成旧卡死已实机闭环。master仍5aeae878、57历史删除未暂存。下文均为历史阶段。

> **2026-10-21 当前生产故障，修复CPU验收已通过：** 生产71839仍卡在原生CPU线程，未替换。缓存账本超限全表扫描已actual-header T0复现并完成5target回归；[修复证据](docs/cache-ledger-stall-repair-20261021.md)。下一步新目录SM75/-j36构建，不把CPU通过当线上恢复。监控126018已运行，当前热PC采样仍待用户；master5aeae878不动、57历史删除不暂存。下文旧“等待复现/已部署”状态保留历史。

> **2026-10-21 当前已部署并等待用户复现：** [停滞诊断修复与验收](docs/debug-evidence-stall-20261021.md)。完整运行包build/debug-evidence-stall-20261021-r2，native9bb1d7dc/Python61b70c2d，库SHA4b8d8aa7…bccf7a0；生产API71839/中文user71840，8080 ready、GPU0–4。保留SSD/20261020；debug/raw/user与独立diagnostics在logs/user-deploy-stalldiag-20261021T001624289280363Z。监控74364每5秒/30分钟（08:48左右只停监控，不停服务），生产模型请求由用户发起，本轮代发0。原T1失败保留，native有限收尾与user复活已分开，真实raw定向关闭；历史几十分钟GPU零负载根因待复现。master仍5aeae878，57历史删除未暂存。下文为历史阶段。

> **2026-10-21 当前修复：** [活跃请求停滞诊断](docs/debug-evidence-stall-20261021.md)。用户已批准修复/fresh build/实测；本轮补原生实际等待点与独立watchdog，不把“无进度”冒充根因。新build/debug-evidence-stall-20261021-r1与GPU5–9/18081短T1，保护生产8958/8959和8080/SSD20261020。完整实现后联合CPU→新构建→最多两短请求；当前实现中，未验收。

> **2026-10-20 用户授权已实际部署：** [新版本部署与监控](docs/debug-evidence-deployment-20261020.md)。23:48:55 ready，8080/server284807/colorizer284806，实际新production库d28cc597…94e7d、native5a4b2d04/Pythonb8e46241已核对。中文user与完整debug日志新目录user-deploy-debugrepair-20261020T154610621587450Z-284801；独立5秒/2小时监控。只启动一次，未停止旧服务（启动前已无服务），未发推理请求，断连实机验收待用户；master未改。下方历史“未部署”状态已过时。

> **2026-10-20 最新交付：** [断连事实源与终态修复](docs/debug-evidence-repair-20261020.md)。新build/debug-evidence-repair-20261020-r1/production已成功，SM75/-j36，库SHA d28cc597…94e7d；native5a4b2d04/Pythonb8e46241。联合失败已定向关闭、独立复核29项及新库依赖2项全过，en/zh/raw无损。中文/英文部署脚本在logs/debug-evidence-repair-20261020-r1/deployment，未执行，由用户切换实测。当前旧服务未动、master仍5aeae878，57项历史删除未暂存；真实GPU/客户端超时/插件源码归责未验收。下面均为历史阶段。

> **CPU阶段更新：** 联合119项首轮3项未过已修正，受影响22项复核全过；实际raw回放无损，尚1项新native库依赖检查待构建后验证。新构建下一步；未部署、未发请求。详见debug-evidence-repair文档与CPU-ACCEPTANCE.json。

> **断连收尾修复候选：** [事实源与生命周期修复](docs/debug-evidence-repair-20261020.md)。两个真实请求已证明abort后幽灵心跳和伪容量不可用；完整候选与联合用例已准备，正式联合验收/新构建待执行，无部署，运行服务不动。不能把插件改写前缀问题说成缓存数据丢失。

> **最新直接原因已定位：** 前762token相同，模型说明由真实模型名变成v1编码路由串，增加238token；同图摘要一致，后续token按238偏移完全相同。该变化使2048起的旧检查点无法命中。优先查用户插件提示词注入，不能归责官方Harness。内存耗尽未获证据；FastLLM断连后伪容量不可用仍需修复，候选和测试未统一验收/构建。用户要求先总结，暂停新增改动。

> **现场续记：** 用户侧/外部已有新服务PID167197，8080再次LISTEN；原63019的请求分析限于旧进程日志。助手未启停。最新依据见8dd57a67调查文档“后续只读现场更新”。

> **8dd57a67现场：** [缓存MISS与断连误报调查](docs/cache-miss-8dd57a67-20261020.md)。请求开始全MISS尚未定位，优先核查多模态/配套状态快照；21:20:49.816已记录断连abort，随后三层不可用是观测注销后旧心跳误报。后续PID63019/63020消失、8080无监听，助手无启停。已有raw快照与SHA，本轮仅只读调查。

> **特定故障核对补充：** 连续对话后三层MISS、几十分钟GPU零负载，现行日志可记部分症状但根因链与等待现场不完整；运行日志明确缓存详细级别仍info，独立于请求观测debug。见诊断能力自审文档“特定故障”节；本轮仅只读核对，无产品/运行改动。

> **2026-10-20 最新自审结论与范围纠正：** [Debug诊断能力核对](docs/debug-evidence-audit-20261020.md)。当前运行日志仅部分满足还原现场/根因分析/修复验证，存在收尾伪容量不可用、SSD时间口径、阶段/采样时间与异常生命周期缺口。用户强调仅核对，已停止进一步产品改动和构建；12个未验收候选源码修改保持未暂存，不能宣称修复完成。master仍5aeae878，运行6项受保护文件SHA/inode均一致，无启停/新请求。下方均为历史阶段。

> **2026-10-20 用户实测准确性核查：** [9b4b9dca计量核查](docs/request-metric-accuracy-9b4b9dca-20261020.md)。主要token/30项速率复算一致，但SSD恢复耗时标签、收尾伪“容量不可用”、最近块速度口径和容量快照刷新存在已确认缺口，未修复；不能宣称全部显示准确。仅日志/源码核查，无新请求或产品改动。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](docs/user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

> **2026-10-20 user 实测反馈修正中：** [终端精简修正](docs/user-terminal-compact-20261020.md)。资源/GPU/窗口信息移至 debug/raw，user 每秒仅阶段/速度/token，容量另行显示。投影已写、验收待执行；运行服务35673不动。

> **2026-10-20 首批修复已交付（未部署）：** [实现、验收与构建收据](docs/inference-status-capacity-repair-20261020.md)。主实现 742a2fda，修正 777f0cb9；CPU/T0 范围通过（首轮夹具失败与定向复核均保留），新 build/inference-status-repair-20261020-r1 构建/165 文件/SM75/依赖/ABI 通过。库 SHA256 4d7a66bb…3dd75102。8080 最近无监听，本轮无启停/推理；真实 GPU/性能待用户实测。下面横幅为历史阶段。

> **构建状态更正：** 首次构建因容量接口访问 private store 失败，已停止；正通过公开 getter 修正并定向验证，尚无可部署新库。详见修复文档，原始失败保留。

> **2026-10-20 修复进度：** [推理阶段与容量显示](docs/inference-status-capacity-repair-20261020.md)。代码 742a2fda；联合 67 项中 65 首轮通过、2 测试夹具修正后定向通过，0 skip；生产构建下一步，未部署，8080 最近无监听。

> **2026-10-20 14:05 +08 当前接续入口：** [完整交接](docs/inference-per-second-handoff-20261020.md) · [新窗口提示词](docs/inference-per-second-next-window-prompt-20261020.md)。分支 `feat/inference-per-second-status-20261020` / `9965204d`；每秒状态与有界重建已完成；旧缓存已关闭；117K/256K 未验收。下文为历史时点原文。

# 请求观测交接入口（2026-10-19）

> 2026-10-19 approved startup defaults: P-State 5s / 5s / 5s / 5%; SSD directory must be user-selected through CLI or explicit environment. With no SSD directory, no automatic disk cache is created. Source changes only; old frozen build is unchanged. See [default settings](docs/prefix-cache-source-defaults-20261019.md).

> 2026-10-19 source defaults update: SSD 256 GiB / L2 off with 4 GiB capacity / v4 / checkpoint 256 / snapshot budget headroom 8 are source defaults; explicit CLI override remains available. See [default profile](docs/prefix-cache-source-defaults-20261019.md). The earlier d63023ef build remains a separate frozen release; a new build is required before omitting its flags.

> 2026-10-19 本地主线合并：全部当前已接受改动以 9207bc9c 为合入源，主线工作树为 /mnt/nvme/LLM/0925/fastllm-master-b21-20261019（master）；原构建来源工作树保留。合并与恢复点见[主线合并记录](docs/request-observability-master-merge-20261019.md)。本次仅本地 Git，不更改运行服务。

> 默认策略：日常运行关闭O_DIRECT、允许系统页缓存；未设置变量等效0。开发物理直读测试才显式选择1；用户部署入口无参数强制0，--direct-io才为1。本次未变更运行中服务。

当前接续先读[最新现场](docs/request-observability-current-state-20261019.md)、[留痕台账](docs/request-observability-actions-ledger-20261019.md)和[新窗口提示词](docs/request-observability-next-window-prompt-20261019.md)。运行时代码d380bf35，物理直读18273.477tokens/s，20K未达；全局无性能退化未证明。历史19.7K/22.69K不计物理SSD验收。

| 当前项目 | 内容 |
| --- | --- |
| 源码 | fastllm-b21-adoption-view-20261019；fix/b21-physical-direct-io-20261019 |
| 运行代码/库 | d380bf35；85b6b417…61b1；后续HEAD为docs-only |
| 最近服务/监控核验 | 110577 / 110595；8080；KV818688；接续需只读重查 |
| 真实物理恢复 | 124928token；6836.575ms；18273.477tokens/s |
| 物理证据 | io_mode=direct；1262次；direct/proc/NVMe均4800638976B |
| 达标预算 | 20K需≤6246.400ms；仍差590.175ms |
| 边界 | 实测永远用户发起；不代发、不自行回退；本次仅文档/Git留档 |

## 历史交接记录（以下均为对应时点原文）

> 2026-10-19 09:11 +08 最新实测：显式O_DIRECT真实物理SSD→L1恢复124928token，18273.477tokens/s、6836.575ms，status=ok。direct/proc/NVMe读取三方均4800638976B；20K未达，差590.175ms。运行时代码d380bf35/库85b6b417；没有同条件完整A/B，全局无性能退化尚未证明。详见[物理直读实测与边界](docs/request-observability-physical-direct-20261019.md)及[完整证据清单](docs/request-observability-physical-direct-evidence-20261019.json)。以下为各时点历史，不作为新实测结论。

> 2026-10-19 09:09 +08 部署就绪时点：代码d380bf35已启用显式O_DIRECT并完成唯一一次部署；库85b6b417…61b1，服务110577、监控110595，8080 ready、KV818688。进程环境FASTLLM_PREFIX_CACHE_DIRECT_IO=1和英文直读启动声明均已核验；代理推理请求0，等待用户实际请求核对direct字节与物理盘。历史19.7K/22.69K由页缓存供数，不计物理SSD20K验收。详见[物理直读记录](docs/request-observability-physical-direct-20261019.md)。下文现场均为对应历史时点。

> 历史快照（2026-10-18）：a90ac85a/99bd5a4b，服务420430、监控420433，KV池818688。23:20实际122880token：19728.365tokens/s、6228.595ms；20K仍差84.595ms，未通过。物理读取96KiB，载荷主要页缓存；全局无退化未证明。证据logs/b21-metadata-deploy-20261018T1511Z/user-request-1-result.json。
> 上一版参考：a8e397b6/68557a2f，108544token为14878.902tokens/s、7295.162ms；已由本轮候选替换，不能当候选实测结果。

> 当前以本页顶部物理直读实测记录和验证边界为准；下文旧现场与局部优化证据为对应时点历史。

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。**当前接续看 28 节（2026-10-18 回退与真实命中），未闭环计数看 25 节，历史批次看 26 节，10K 演进看 27.7。**

- 源码/分支：本目录，`fix/pstate-accesslog-silent-20261015`，HEAD `4c2ce5fa`；无代码改动，交接文档有未提交更新；本批提交 `6aaaa367`→`4c2ce5fa`（记录级预取、预取流水线、发布写时复制、发布七段计时、commit 键压缩），文档提交见最新 HEAD。
- B21 性能：**10K 已达成**——128000-token 用户实测 `restore_tokens_s=10545.411`、总恢复 12.138 s（原始 4269.352 的 2.47x）。**B21 不关闭**：用户最终要求 20K，需要总恢复 ≤6.40 s；当前分段 读取 5.37 s / pre_publication 3.84 s / 发布 2.91 s。
- 未闭环仍 16 项（确认10、待核查5、性能门禁1）；B01/B02 核心已修范围保持，其他完整矩阵未因本次提速自动通过。
- 固定 build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（v9，10K 版本）。
- **2026-10-18 08:48 +08 快照：8080 无监听，server/colorizer 已退出，GPU0–9 显存 0，监控 324148 已退出。** 原 user 服务 320245 在 22:36 后不再存在，原因未采集；新窗口不得自动重启，部署/重启由用户决定。
- 原完整直接 user 命令在唯一方案 27.3 及 `logs/user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt`；不换 SSD/日志/端口/GPU，不加 T1 限制，不替换包装脚本。
- 证据：`logs/ssd-read-amp-t0-20261017T1145Z`（T0/strace/sweep/报告）、`logs/user-deploy-monitor-20261017T2035Z…2205Z`（逐次部署边界/样本/publish-t0/ready 收据）、`logs/debug-user-deploy-20261016-r8.*`（原始时间线）。
- 回退点：`checkpoint/pre-b21-t0-20261017T1144Z`（优化前）、`checkpoint/b21-10k-20261017T2230Z`（10K 版本）。未 push。
- 新窗口复制入口：[docs/request-observability-next-window-prompt-20261018.md](docs/request-observability-next-window-prompt-20261018.md)。先记录 actions 再读取/命令；不把后台采样当 AI 实时分析，不重发长请求定位，不降低校验或性能标准。

## 【2026-10-18 11:00 +08 B21 回退窗口交接】

### 现场（写文档时点）

- 源码：HEAD `1967522f`（docs-only；代码 `4c2ce5fa`），工作区**干净**；分支 `fix/pstate-accesslog-silent-20261015`。
- 库：`ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（回退源码重建，逐字节一致）。
- 服务：8080 LISTEN，pid 88386（旧库）；监控 pid 91713（2 s，run `logs/user-deploy-monitor-20261018T1015Z`，约 11:15 到期）。
- 候选库 `bfc5a01b` 已回退；全部改动在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`。

### 本窗口做了什么

候选 `bfc5a01b`（读取单次拷贝 + block JSON parse-once + state-refs 与预取重叠 + native H2D 分段 + 零初始化移除 + 同构布局直拷 + Record 按 pool 并行 + adopt 按 manager 批量）。T0：读取 478.2 → 203.4/217.0 ms（约 2.2x），摘要与哈希字节完全一致；hostlimit、direct-publish PASS。commit key 复用试过无收益已回退。

用户 10:2x 要求立刻回退；已回到 `4c2ce5fa` + `ac98f7b3`。回退原因不是已证实的代码回归：候选库首条请求（91808 token）MISS 的取证显示，lookup 只看 token/media 前缀，v9 的 128000 检查点比它长、91776 是另一段；且候选库写出的 90112 检查点被回退后的旧库直接命中，说明写路径/身份键兼容。详细取证见 contract 第 28 节。

### 回退后的真实命中（旧库）

`…2999df08…`，92534 token，L3→L1 90112：read 3767.888 ms（782.171 MiB/s）、import 4758.969（pre_pub 2824.366 + l1_pub 1920.651）、total 8528.494 ms、restore_tokens_s 10565.992、payload 3090294253 B；publish identities 176.951 / lease 206.305 / callback 401.966 / adopt 347.094 / commit 637.424。

### 接手第一步

1. 读 `docs/request-observability-contract-20261016.md` 第 28 节 + `EXPERIENCE.md` 末尾 2026-10-18 的 8 条 + `docs/request-observability-next-window-prompt-20261018b.md`。
2. **不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令。
3. 是否重试候选由用户决定；重试时先后台构建、跑 read-amp T0（摘要/哈希字节一致）+ hostlimit + direct-publish，再由用户下令部署一次，并用“同前缀且长度 ≥ 检查点”的请求验证命中。


---

## 【2026-10-18 18:15 +08 B21 交接：读/发布实测、已回退实验、下一步】

### 现场（先只读核对，不要自动启停）

- 分支 fix/pstate-accesslog-silent-20261015，HEAD **989be2bc**（Revert 重叠实验），工作区干净。
- 部署库 **ee86cd0c2f412052f1bf13438bf2be0fa3e605960d7d91b24c4cbc7e55351420**。
- 服务：8080 LISTEN，pid 77808；监控 pid 81757（2 s，run logs/user-deploy-monitor-20261018T1810Z，3600 s）。
- KV 池 818688 token；GPU0–4 已加载。

### 最近一次真实命中（102400 token，payload 3,495,151,955 B）

| 指标 | 值 |
| --- | ---: |
| read_ms / read_mib_s | 3632.959 / 917.499 |
| cache_load_phase | blocks=400 push 20.3 parse 0 dispatch 7.5 join 1632.7 loop 1662.1 window=48 |
| cache_read_profile | routeB disk 7608.8 / digest 14.2 / extract 11604.8；records 517，record_mb 3741.9，extract_calls 3616 |
| cache_h2d_profile | state 135.0 / readmany 370.0 / assemble 1876.6 / h2d 800.3 / kv 3246.5 |
| publish | 2110.0（commit 710.9：prepare 526.4、alloc 151.0；callback 484.9；adopt 402.6；lease 233.1；identities 200.3） |
| 总恢复 / tokens/s | 9252.266 ms / 11067.559 |

read 3.63 s ≈ 盘 2.3 s（线程累加 7.6 s ÷ 16）+ 哈希 1.2 s（11.6 s ÷ 16）串行；主线程 400 块仅 28 ms。

### 本轮实验与结论

| 实验 | 实测 | 处置 |
| --- | --- | --- |
| 去掉装配缓冲零初始化 | kv 2733.9→2446.9 ms | 保留（d0345a39） |
| identity 判定放宽 | 无变化 | 观察 |
| scratch 复用 | assemble 1756→1830 ms，无收益；库 c7699331 于 14:48 触发 unspecified launch failure，GPU0–4 掉驱动（后恢复） | 回退，不再使用 |
| A/B 重叠（读 vs 哈希） | read 3633→5118 ms，disk 7.6→15.2 s，extract 11.6→21.1 s（线程翻倍互抢） | 回退（989be2bc） |
| CanonicalKey 并行预计算 | T0 2.56M 身份 14103.9→13799.1 ms（2.2%） | 未部署，改动撤回 |

### 硬件实测

- CPU E5-2696 v3（18C36T，AVX2，无 SHA-NI、无 AVX-512）。
- Digest：337 MB/s（1T）/2.86 GB/s（16T）/4.62 GB/s（32T）。
- SHA-512 666 MB/s vs SHA-256 468 MB/s（1.42×，改身份长度与格式）。
- SSD DAPUSTOR 2.9 GB/s（O_DIRECT）；恢复时设备吞吐 1.61 GB/s。

### 下一步候选

1. 读：有界 8+8 流水（总线程不变）或提高 I/O 深度；T0 先验证线程数不翻倍。
2. 发布：按身份分片并行提交；离线探针 test/api/ssd_ledger_commit_t0.cpp。
3. assemble：先加真实 memcpy 字节计数；12.8 GB（32768×409408）是推断，未证实。
4. H2D 0.80 s 接近上限，不再压。

### 复现

    cd /mnt/nvme/LLM/0925/build/request-observability-20261016
    cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
    make -j36 fastllm_tools

重建前必须把运行中的 tools/ftllm/libfastllm_tools.so cp 到 logs 目录保 inode，再 mv 走，不能就地覆盖。
启动脚本：logs/user-deploy-monitor-20261017T2035Z/launch-20261017T2035Z.sh。
监控：host-probes/user_deploy_monitor_20261017T102123.py --pid <pid> --run <dir> --duration 3600。

### 纪律

不自动启停/部署；任何 restart/deploy 需用户逐字指令；动作先写 logs/actions.jsonl；构建 -j36+SM75；没实测不报数字。


证据总包（所有原始数字与来源路径）：docs/request-observability-b21-evidence-20261018.md。


## 2026-10-18 后续 T0 阶段更新

上一轮有界读流水阶段结论（2026-10-18）
----------------------------------------

本轮只在 build/host-probes/b21-bounded-read-t0-20261018-r1 生成 CPU-only store 副本；生产源码未改，库仍为 ee86cd0c…51420。7 个 root 的内容/顺序/校验字节一致，工作线程峰值16，候选记录/队列峰值10/32。357523500 B root 四组冷缓存配对的中位数：基线 266.4425 ms，8读+8校验 266.1070 ms，差 0.1259%；无实用收益证据，不采用，不为此候选继续调参或补跑。

唯一联合验收在第29/32个进程停止，退出码1：中途取消的基线返回 ssd_read_cancelled、objects=1/hashes=0；探针错误要求失败后的部分输出完整配对，触发断言。候选中途取消及两侧损坏控制未执行，不能称整轮通过；原始记录保留。

初次 CMake 因未指定 SQLite 路径失败；核对原 build Cache 后复用 /home/sy/miniconda3/include 与 /home/sy/miniconda3/lib/libsqlite3.so，后台 make -j36 成功。独立探针 Cache 明确 CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75。未构建生产库、未部署、未启停服务、未启动监控、未用 GPU 或长请求。

计量纠正：7608.8ms/16=475.55ms、11604.8ms/16=725.30ms；旧文据此写成2.3s/1.2s墙钟不成立，累计忙时除线程数也不等于阶段墙钟。102400 token 达到20000 tokens/s需要总恢复≤5.120s；门槛不变，最新生产测量仍为9252.266ms/11067.559 tokens/s，本轮没有新生产测速。

现场：此前沙箱不可见不能证明宿主退出；后续宿主快照曾见77808/8080。最近真实宿主核对无服务/监控、8080无监听；本轮没有启停，退出原因未知。不能开始新版本实测。

原始证据：/mnt/nvme/LLM/0925/logs/b21-bounded-read-t0-20261018T104603Z/（原stdout/stderr、run_joint_suite.py、t0-pipeline.patch）；本阶段分析：logs/b21-ledger-20261018T112102Z/read-pipeline-closeout.json。
输入：测试/b21-bounded-read-t0-20261018-r1/manifest.json，SHA256 960afb44a75cc43c6fda9bcba4722748ee784a30c2d975410799fe6c957f94e1；隔离缓存SSD/b21-bounded-read-t0-20261018-r1。

用户现已明确要求继续；下一项为 ledger 发布准备，保留单批原子提交，最小改动后做一轮完整联合T0。不自动启停/部署；阶段性汇报、中文本地提交，不push。


## 2026-10-18 最新局部优化阶段接续

代码5fb9a761：装配预索引/ranges一次解析+按manager批量发布，保留原子提交、回滚、摘要和同步。一次联合T0通过：完整host装配2695.2235→952.0405ms（-64.6768%）、发布函数999.375→809.506ms（-18.9988%）。这不是GPU或端到端实测。后台SM75/-j36构建成功，error=0；候选库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e。

候选未部署：原服务202987仍映射旧库67b72e4e，监控203872，进程/到期须重查。旧版最新真实请求106496token：9333.511ms、11410.068tokens/s，payload主要OS页缓存。20K未达成，不能说优化到极致或硬件到顶。

用户要求重写放最后，先优化并留痕；下一步以候选实机分段/真实字节确定剩余局部优化。不重复失败路线，不自动启停/部署。scratch“已回退”文案与源码不符已记入经验，本轮未动缓冲生命周期。

详见[局部优化阶段证据与重写经验](docs/request-observability-local-opt-20261018.md)。原始证据logs/b21-local-opt-20261018T124307Z/，包括JOINT-T0-RESULT.json、DELIVERY.json、REWRITE-LESSONS.json及所有原始stdout/stderr。


## 2026-10-18 本轮部署就绪与持续授权

2026-10-18 最新部署更新：代码5fb9a761已部署，库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e；服务245447，监控246359，8080 ready、/v1/models HTTP200、KV池818688；日志logs/b21-local-deploy-20261018T131442Z/，ready-loaded-service.json为原始收据。等待用户实际请求，未代发推理；端到端20K尚未验证。

用户最新持续授权已追加LIMITS.md：每轮优化验收/构建成功后直接部署一次、开监控并通知实测，不再重复询问；失败报告、不循环重启或擅自回退。该最新指令覆盖旧“每轮再次询问”的限制解释。下文“候选未部署”为部署前时点历史，不代表当前现场。


21:40 +08：a8e397b6修复全局head映射及重复拷贝，23项独立参考T0通过，复制13→3.25GiB，host装配974.8965→535.5680ms。生产后台构建中；尚未部署。state_ms不是索引准备，旧归因已纠正。历史A/B同含映射错误，status=ok不能证明内容正确；详见局部优化文档末节。回退标签checkpoint/b21-13k-local-opt-20261018T1331Z。


21:51 +08：a8e397b6已构建并部署，服务276244/监控276247，库68557a2f…ec1ab，ready收据logs/b21-head-range-deploy-20261018T1345Z/ready-loaded-service.json；等待用户实测。启动器旧路径导致一次prelaunch失败已修正、留痕并向用户报告；实际native仅启动1次。当前以本文顶部部署及局部优化文档末节为准。


21:58 +08 新版用户实测：108544token，14878.902tokens/s、总7295.162ms；read3952.559/import3340.598/assemble174.115/publish1646.986ms。实际复制3556769792B，按token降75%；物理读取216KiB，载荷主要页缓存。status=ok，输出6901token。20K还需省1867.962ms，下一步重点读取/校验和Record/adopt；详见局部优化证据末节。


22:21 +08：JSON复用实验冷-4.61%/热-6.38%，正确性19项通过、收益门槛未过；仅本地实验提交，未构建生产/部署/回退。详见局部优化文档末节和logs/b21-publish-hash-20261018T1402Z/EXPERIMENT-CLOSEOUT.json。


最新CPU候选a90ac85a（含a4893674）：重复块验证和manifest存活已优化；三版联合111进程正确性通过，相对当前线上time/CPU/RSS所测均不更差，preJSON仍有约0.6MiB元数据peak残差。生产未构建/部署，下一步按持续授权构建部署监控；详见局部优化文档末节与logs/b21-metadata-validation-20261018T1453Z/manifest-lifetime/CPU-DELIVERY.json。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。


## 2026-10-20 唯一源码补救进行中

唯一源码为 `/mnt/nvme/LLM/0925/fastllm`，分支master，代码基线3add7de1。此前删除其他源码目录导致旧CMake来源失效；不把Git/SHA检查算成运行验收。用户当前已明确要求全新构建、一次部署和监控，推理实测只由用户发起。本次构建目录 `/mnt/nvme/LLM/0925/build/master-release-20261019T231918816497Z`，证据目录 `/mnt/nvme/LLM/0925/logs/canonical-master-rebuild-20261019T231918816497Z`。当前状态：待构建/CPU/启动验收；未宣称完成。逐条复盘见EXPERIENCE末节与运行目录INCIDENT-REVIEW.json。现存evidence删除记录不恢复、不暂存，不继续清理任何目录。


## 2026-10-20 当前交付状态（覆盖前文旧现场指针）

唯一源码 `/mnt/nvme/LLM/0925/fastllm`，master。新构建 `/mnt/nvme/LLM/0925/build/master-release-20261019T232533615525Z` 已通过构建与CPU/产物联合验收；库SHA256 `518076d2d8cf3d74947bae1631bde89fad0f13e7ffc5fdf6ffffc48c675fb482`。证据目录 `/mnt/nvme/LLM/0925/logs/canonical-master-rebuild-r2-20261019T232533615525Z`。用户已批准原路径新建空SSD缓存，服务55252/监控55589已启动，尚在加载，等待启动ready核对；GPU推理请求仍仅用户发起。旧缓存/旧二进制缺失不抹去，旧目录删除不因本次构建通过而被认定无影响。


## 2026-10-20 最终启动收据（当前现场）

构建与CPU/产物/启动检查已通过：唯一源码fastllm/master，构建 `/mnt/nvme/LLM/0925/build/master-release-20261019T232533615525Z`，证据 `/mnt/nvme/LLM/0925/logs/canonical-master-rebuild-r2-20261019T232533615525Z`。服务55252/监控55589，8080已就绪，模型列表HTTP200，KV818688，库SHA518076d2d8cf3d74947bae1631bde89fad0f13e7ffc5fdf6ffffc48c675fb482。用户明确批准新建的SSD/20261019为空缓存，历史缓存没有恢复。未代发推理，等待用户实际请求。该收据不是全部功能/未合并分支/输出/并发/性能无损验收。旧删除及首次重建失败不得被本次通过掩盖。


## 2026-10-20 请求全阶段每秒状态修复（修复分支，未部署）

修复分支 `fix/request-phase-heartbeat-20261020`，代码检查点 `0c97b019`；master 保持 `5aeae878`。每秒 phase_status 先产生 debug/raw事实，再由user复制显示；Python准备和native执行独立计时，真实阶段/计数与unknown分开。联合CPU原生三模式通过，Python首轮4个错误子用例已定位并最小修正，受影响10项复验通过；两个native context用例因源码树无库未执行。全新SM75/-j36后台构建中，未部署、未代发GPU请求。卡死根因未确认，不把观测修复当作死锁已解决。详情见[本批证据与限制](docs/request-phase-heartbeat-20261020.md)，原始证据在 `logs/phase-progress-fix-20261020T013307419007Z/`。


## 2026-10-20 本批新构建与产物验收完成（未部署）

记录时间：2026-10-20T02:04:46.123579+00:00。代码检查点 `0c97b019`；修复分支 `fix/request-phase-heartbeat-20261020`，master 仍为 `5aeae878`。全新构建 `/mnt/nvme/LLM/0925/build/request-phase-heartbeat-20261020T015356058857Z` 已成功，后台 `make -j36 fastllm_tools`，`CMAKE_CUDA_ARCHITECTURES=75`，error行0、峰值69个编译器进程，实际库仅SM75。新库SHA256 `127aea60868925635b34affa31fe0f19ffda092371e103a886adf0b02902b512`；165项打包文件与源码逐项相同、动态依赖无缺失、按public ID注销ABI符号和直接部署命令语法检查通过。日志仅在logs，所有编译产物/临时文件均在build的新子目录。

CPU验收最终范围详见 `logs/phase-progress-fix-20261020T013307419007Z/CPU-FINAL-RESULT.json`，产物收据为 `ARTIFACT-ACCEPTANCE.json`。首轮Python失败及受影响10项复验均保留，两个native context测试未执行；不写成首轮全部通过或全部功能验收。当前未部署、未启停现有服务、未发GPU推理请求，卡死根因和用户实机表现未验收。用户自行部署的完整直接命令保存在 `logs/phase-progress-fix-20261020T013307419007Z/DEPLOY-COMMAND.txt`，使用本批新构建、L2 off、系统页缓存和用户指定的SSD/20261019；未代执行。


## 2026-10-20 启动每秒状态补齐与真实 OOM（记录于 2026-10-20T02:28:32.955598+00:00）

前一代码0c97b019只完成请求阶段的独立状态观测，遗漏模型部署启动；不能把当时CPU/产物通过写成启动可用。用户于10:08:59自行启动PID563449，最后可见日志为max-batch sampling prefill（batch8，总2048token），10:13:37内核global OOM杀死该进程。原始内核记录：`anon-rss:60862836kB`（约58GiB）、swap已耗尽；整机RAM约62GiB。原始证据 `logs/warmup-stall-inspect-20261020T021354051262Z/exit-inspect-1.log`。进程退出后可用内存约58GiB，当前记录不支持“旧进程kill残留”归因，但不能排除新版本引入/触发回归。具体分配点尚未定位，不把OOM现象本身冒充已定位的软件根因。

用户现明确“先把每秒显示做完，user必须debug子集”。本批代码检查点1123e040，仍在fix/request-phase-heartbeat-20261020，master保持5aeae878；仅增加观测，不改batch/上下文/NUMA/L2/资源配额或算法。复用ModelLoadProgress原有回调，无新ABI；native真实操作前发布warmup:<detail>，未知进度0/0不冒充完成比例。Python共同采集器从初始化、模型/权重加载、warmup、DFlash、KV校准、SSD初始化到API/P-State/Uvicorn准备每秒产生startup_status原始事实，包括实际VmRSS和MemAvailable，失败取unknown；ready/fail/close停止安排新快照。SIGKILL无法执行进程内收尾，不能承诺被杀后该进程仍继续输出。

user/debug共用同一采集和事件schema；user不另建计时、内存采样、计数或推算。加载原日志原样透传，启动新状态同样不着色；ready后仍按原投影规则。raw完整保存，颜色仅终端。启动早期Python和之后native seq的计数域交接不构成已验证的pre-ready全局递增保证，原source/seq/单调时间保留，不回填或重排。

一次联合CPU验收76项全部通过（startup13、request11、preparation6、projection29、terminal8、P-State9），零失败、零跳过，包含真实一秒无callback输出、user/debug同源值、资源真实单位/unknown、off无线程、输出阻塞下callback/清理、原加载透传、raw无ANSI与原事件/工具顺序。证据 `STARTUP-JOINT-CPU-RESULT.json` 与 `startup-joint-cpu.log`（上述证据目录下）。此为CPU有限范围，未重新部署、未发GPU请求、未验证OOM已解决。

本批全新构建目录 `/mnt/nvme/LLM/0925/build/startup-phase-heartbeat-20261020T022647486054Z`，后台SM75/-j36构建中，不复用或覆盖旧库。构建与产物实际完成另追加收据；本段不宣称正常部署/性能验收完成。


## 2026-10-20 启动／请求每秒状态本批交付完成（未部署）

代码1123e040已在新目录 `/mnt/nvme/LLM/0925/build/startup-phase-heartbeat-20261020T022647486054Z` 完成后台SM75/-j36构建，退出0、Built target fastllm_tools、error行0，编译器进程峰值66；165项打包文件逐项与源码一致、动态依赖无缺失、实际库仅SM75。库SHA256 `f478299853c367c0ce1d80a0d0d46b7d28dc4baaee21591be9ff570b607c7c65`。76项联合CPU检查零失败/零跳过，收据 `STARTUP-JOINT-CPU-RESULT.json`、`STARTUP-BUILD-RESULT.json`、`STARTUP-ARTIFACT-ACCEPTANCE.json` 均在 `logs/warmup-stall-inspect-20261020T021354051262Z`。

启动raw每秒采集是user/debug共同事实源；终端没有新增采样或推算。启动前保留原文不着色；请求阶段仍是debug/raw严格投影。默认off不创建状态线程，原NDJSON单独维持既有行为。状态和内存显示已实现并通过本批CPU/产物检查；未启动模型、未部署、未发GPU请求，不能宣称真实启动/全部功能/性能验收通过。之前PID563449主机OOM及推理卡死都未确认解决；用户当前要求先完成每秒显示，后续不得擅自重启或降低参数试错。master保持5aeae878，旧构建和此前代码提交不覆盖、不回退。


## 2026-10-20 用户澄清：每秒显示仅用于推理，部署保持原样

记录时间：2026-10-20T02:47:07.107136+00:00。用户指出启动时出现大量startup_status并明确要求“我要的是在推理时打印”。此前将要求扩大到模型部署每秒采样是代理的范围理解错误；不能以此前新增CPU测试通过作为需求正确的证明。以本节覆盖前文“启动心跳自动启用”的交付指针，原始历史记录保留。

最小修正代码03a74c9a：server入口不再把FASTLLM_OBSERVABILITY_MODE传给StartupProgressReporter；启动观测默认明确off，不继承推理环境变量。原有--startup-progress默认off及用户主动选择的legacyNDJSON行为保留。部署原加载日志原样透传；推理请求的Python准备/native阶段独立每秒phase_status不改。user依旧是共同debug/raw原始事实的严格显示投影，不独立计时、采样或补值。本批没有回退此前请求观测优化，没有修改模型算法/缓存/批量/NUMA或其他默认参数。

一次联合CPU验收77项全部通过，零失败、零跳过（startup14、request11、preparation6、projection29、terminal8、P-State9），其中新增边界用例实际调用抽出的server入口，以真实启动reporter和CPU假加载验证off/user/debug均不创建启动线程或输出且加载原文逐字保留；既有真实一秒请求状态、原始字段/顺序/无ANSI等仍通过。证据 `logs/inference-only-heartbeat-20261020T024449387374Z/JOINT-CPU-RESULT.json`、`joint-cpu.log`。

仍在fix/request-phase-heartbeat-20261020分支，本批不会改master，不启停用户当前服务，不代发GPU请求，不覆盖旧库。全新SM75/-j36后台构建目录 `/mnt/nvme/LLM/0925/build/inference-only-heartbeat-20261020T024449387374Z`，构建状态随后按真实收据补充。现有已启动旧进程不会被源码修改热更新。主机OOM具体分配原因与推理卡死未确认解决，本次仅修正显示范围。


## 2026-10-20 仅推理每秒显示修正交付（未部署）

代码03a74c9a；77项联合CPU检查全部通过、零失败零跳过。新目录 `/mnt/nvme/LLM/0925/build/inference-only-heartbeat-20261020T024449387374Z` 后台SM75/-j36构建完成，error行0，165项打包文件与源码一致、依赖无缺失、实际库仅SM75。库SHA256 `705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3`。收据与原始记录：`logs/inference-only-heartbeat-20261020T024449387374Z/` 下JOINT-CPU-RESULT.json、BUILD-RESULT.json、ARTIFACT-ACCEPTANCE.json。部署时不自动启用每秒状态，原加载输出保留；每秒phase_status限推理请求，user是debug/raw投影。未启停服务或发GPU请求；OOM与卡死未确认修复。master保持5aeae878，此前代码与旧构建不覆盖。


## 2026-10-20 最终交接状态（用户已结束本代理）

最新完整交接：`docs/request-observability-handoff-20261020.md`；新窗口提示：`docs/request-observability-next-window-prompt-20261020.md`。唯一源码fastllm，修复分支fix/request-phase-heartbeat-20261020；代码03a74c9a，master仍5aeae878，未合并/回退。最新build/inference-only-heartbeat-20261020T024449387374Z，库SHA705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3。77项CPU/新目录SM75/-j36构建和产物检查通过；实际用户启动仍失败，推理期每秒显示未完成真实客户端验收，不能宣称全部运行验收成功。

03a仅纠正误加的部署心跳联动：加载保持原样，推理每秒phase_status保留，user是debug/raw严格子集。首次启动被host OOM杀死已有内核证据；64.236GiB真实control.log的索引重建会ReadWholeFile整读，master同样有此代码；当前是否实际触发重建尚未查核，无分配栈/CPU复现/修复。一次startup原始阶段runtime_buffers明确且RSS暴涨；并行-j36构建的内存竞争未量化，不得用未排除混杂的数据断言单一根因。control.log是权威缓存记录，禁止当普通日志删除。只读快照11:03+08时无服务/8080监听，后续需再核对。

用户最新只授权更新文档/交接；本代理已停止实现与调查，没有再构建、部署或GPU动作。下一AI先只读核对后等用户指定基准/回退或修复方向。所有历史“自动部署/当前PID/旧源码路径/最新构建”只属当时时点，禁止直接执行旧入口。57项历史evidence删除保持未暂存；旧损失和留痕缺口不因新提交抹去。


## 2026-10-20 master新目录基准完成与本代理停止

真实追加时间：2026-10-20T03:55:19.316383+00:00。本次用户已指定核查master并建立新目录基准，该CPU/构建任务于11:43:24+08完成；现用户要求更换AI，仅更新文档交接，不继续实现/构建/调查。完整事实、失败/skip、三份库及权限见 docs/master-baseline-handoff-20261020.md，新窗口使用 docs/master-baseline-next-window-prompt-20261020.md。

master仍5aeae878，最近产品源码3add7de1，最近两次master提交都只有文档。Git fsck通过、源码对比无额外产品改动、旧master库SHA核对一致，但57项历史evidence删除仍在，不能保证整个项目从未受损。临时detached构建结束后已回fix/request-phase-heartbeat-20261020，文档前HEAD79be40b7，产品仍03a74c9a；master未改，删除状态未暂存。

新冻结基准 /mnt/nvme/LLM/0925/build/master-baseline-20261020T033751530535Z；库SHA256 f7abab0ea103b8776baf0d2c1d645a140c76c74600e063ddf4decf278ca8524b。66项CPU无失败、1项原生事件probe缺失而skip；SM75/-j36正式编译退出0、error行0、峰值68，181文件/ldd/仅sm75/CPU能力0x1c通过。原worker869290已退出，总收据 logs/master-baseline-20261020T033751530535Z/FINAL-BASELINE.json。未部署、GPU请求0，当前64GiB缓存上的模型启动/实际基准未验收，不保证可正常部署。

首次 logs/master-baseline-20261020T033618432175Z 因harness把预期skip判失败而停止，未配置/编译；修正仅logs脚本后第二目录重跑CPU并正式编译一次，原失败保留。完成后未及时反馈、首轮脚本造成重复和前期推进慢均由本代理承担，详见完整交接。新master基准未包含请求心跳修复；当前源已回修复分支，禁止直接make冻结master目录混入新代码。

启动OOM、runtime_buffers内存暴涨、64GiB控制日志整读缺陷、catalog触发待核实、旧并行构建混杂、原vision之后卡死均未解决；禁止删除权威control.log。GPU启动与实测永远用户进行，下一AI先只读核对现有收据，不为接手重跑测试或构建，具体运行或修复动作待用户指定。
## 2026-10-20 推理每秒状态与有界重建（当前线）

分支 `feat/inference-per-second-status-20261020`（从 master `5aeae878` 新建，未复用旧心跳分支），HEAD `402fd3fa`。相对 master 只改 Python 与两处 C++/头文件。

已完成并有证据：
- 每秒状态：native + python 双来源，user 行分源标注；空闲每秒 `0 events` 照样打印；一秒内多条全部输出，不去重不合并；行首时间戳（本地 logger 前缀 / native 的 timestamp_utc）；CPU/内存/GPU 由单例采样器每秒采集；`--user-log` 保证无终端时 user 视图仍落盘，`server.log`/`raw.log` 始终是 debug 全量。CPU 42+8+5 项通过；真实 raw 回放 208/208 条一一对应。
- 有界重建：`ControlLogReader` 逐条 pread + 增量 SHA-256；生产日志 9,694 条扫描峰值 RSS 379MB；合成 2.1GiB 日志旧 4470MB → 新 377MB；撕裂尾/全零尾/坏摘要与旧实现逐字段一致。
- 元数据上限：写入侧允许 >1MiB、读取侧拒绝，导致 `seq=1722`（1.36MB restart-prefix）报 `v4_record_length`；已统一上限并补写入校验，离线可解码全部记录。

旧缓存问题已按用户决定关闭：`SSD/20261019` 可舍弃、不再追服务侧的 `v4_record_length` 差异（诊断上下文保留）；目录未删除。当前以全新空缓存运行为准。117K/256K 长上下文仍未验收。

纪律：能后台执行的必须后台；阶段结束立即写 actions/经验/本文/任务状态，不等提醒。


## 2026-10-20 交接补充：两个新未闭环项

1. **多次请求后 SSD/L1/L2 缓存突然失效**：未定位、未修复。现有日志只有零散 `no_published_checkpoint`（catalog 已有 checkpoint 时仍报）与 L1/L3 零星命中，没有 `invalidat*`/`evict*`，也没有同一前缀 hit→miss 的连续记录。下一步应是 T1 受控复现（同前缀连发 N 次，逐次记录 `cache_candidates`/`cache_restore_begin`/`cache_result`/checkpoint 发布），不是长跑。
2. **缓存剩余容量显示**：底层支撑已核实。SSD 用 `DiskPrefixCache::CapacityStatus()`（`limit_bytes`/`physical_bytes`/`live_bytes`/`garbage_bytes`/`phase`/`live_checkpoints`，现成且已有调用点）；L1 用 `manager->maxPages` 与 `FreePageCount()`；L2 容量用 `Qwen35L2HostKVPoolLimitBytes()`，已用计数 `Qwen35SpillStats.poolBytes` 受 `FASTLLM_PREFIX_CACHE_SPILL_STATS` 影响。尚未实现；L2 采用“打开统计开关”还是“补直接 getter”需用户决定。


## 2026-10-21 活跃请求停滞诊断：CPU阶段完成

已完整接入独立native try-lock诊断registry、真实operation/resource/tid/start/end、64KiB ABI及独立Python watchdog。普通status/reporting/logger阻塞仍可直接fsync诊断sidecar；实际等待线程优先于128线程上限，记录当前Python栈、/proc线程等待与maps原始证据。默认off/user不启用诊断，debug仅活跃请求启用。

联合CPU/T0：140项，0失败、0错误、1跳过（源码树无原生库的NativeContextLengthTest）；新native真实mutex和18项独立watchdog均通过。原始证据logs/debug-evidence-stall-20261021-r1/joint-r1/RESULT.json。尚未构建或GPU验收，不能宣称卡顿根因已修。

限制：native入口栈8帧/最多16类，可能由早期标签耗尽，明确标记label_budget_exhausted；入口栈不是当前native用户态栈。TP/L2部分后台线程未关联request operation，依赖有界进程线程证据。系统UTC同步未核验，时钟来自实际OS，不承诺外部绝对时间100%准确。

下一步新build/debug-evidence-stall-20261021-r1/production，SM75/-j36并启用离线行号符号；冻结commit后不得动源，构建后一次GPU5–9隔离T1（18081，最多两请求）。生产8958/8959、8080与原build/cache不动，master保持5aeae878；57项历史删除不暂存。


## 2026-10-21 fresh构建阶段完成（GPU实测进行中）

源代码冻结9bb1d7dcc22f7bea58c3a1cab46fb01b23290858。全新build/debug-evidence-stall-20261021-r1/production配置/编译exit0，SM75/-j36，实际编译进程峰值68（含nvcc及其子编译器），error:0；[100%] Built target fastllm_tools。库SHA256 4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0。静态核对sm75-only、依赖、5个观测ABI、.debug_line/-g1、101个Python拷贝和manifest全部通过。构建收据logs/debug-evidence-stall-20261021-r1/build-artifact/ARTIFACT-RESULT.json。

当前启动既定GPU5–9一次两请求T1，端口18081、专用SSD，1秒诊断阈值仅用于自然图像阶段留证；同时做新库定向CPU/真实raw回放，尚未宣称实机成功。生产8958/8959与8080仍保护，不替换。全部完成后才保存最终文档提交，避免构建冻结HEAD漂移。


## 2026-10-21 一次T1原门禁失败与定向修复（不得抹去）

唯一一次GPU5–9/18081实测已完成并收尾：normal1720in/16out，HTTP200/DONE，5.295s；另图role后1.001063473s断连，API终态cancelled。原runtime/RUNTIME-RESULT.json保持passed=false/exit1，不改写不重跑。精确失败为API取消终态后1.033599014s的source=native progress，随后abort_requested原生cleanup/native_closed；两API均唯一终态，终态后Python callback/progress/request_status为0。此为仍在执行的原生forward有限收尾，不是持续Python假处理中；debug必须保留。

实际发现user显示缺陷：UserTerminalView完成时pop请求状态，晚到同publicID的原生prefill_summary/prefill_speed/native_first_token会重新建立状态，显示‘完成’后的活动。正在仅修user终态tombstone，用本次真实raw en/zh CPU回放验收；不删debug，不为了修纯显示重复GPU。全部native与watchdog源码保持9bb1d7dc。

诊断内容门禁实际通过：3份约388–400KB真实JSON，native_forward/vision_encode及API条件等待、真实TID/resource/elapsed、Python当前帧和/proc权限错误完整；运行线程优先采集。addr2line解析入口到EncodeVisualItems/Prepare/FetchResponseTokensBatch。kernel_stack均errno13，190–195任务仅取128，不能宣称完整当前原生栈或证明死锁根因。

收尾保护核对通过：自有56080/56079已结束，GPU5–9空闲，生产8958/8959、8080及库映射未变，生产SSD未动。24个5秒样本峰RSS约9.35GiB、最小HostAvailable约26.66GiB；不代表内存泄漏长期验收。失败、原始日志、独立重分类和语义审查均保留在logs/debug-evidence-stall-20261021-r1/runtime与native。


## 2026-10-21 最终user修正、独立新包与生产部署授权

本轮代码：native9bb1d7dc；user61b70c2d。user终态后不再被原生有限收尾激活（保留最多4096近期public owner，错误保留、新owner复用handle正常）。新identity hook已修尾部空白解析；原61项定向gate的3个失败/1skip保留，2个失败方法+真实完整raw+原生raw探针4项定向复核0失败0错误0skip，不重复全部CPU/GPU。真实raw修前en/zh各3条终态后活动→修后0，原debug/raw/off逐字节一致。

最终完整包build/debug-evidence-stall-20261021-r2，复用本轮fresh SM75/-j36已构建实测的原生.so4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0，只刷新纯Python user投影。新manifest分别记录native9bb1d7dc/Python61b70c2d，原build_info保留9bb来源。101个Python/5ABI/原r1前后哈希通过；r2实际CLI en/zh/debug及独立ABI再验exit0，未为纯显示重复C++编译或GPU请求。包装收据logs/packaging-r2/PACKAGE-RESULT.json，r2-validation/RESULT.json。

用户最新明确“那么就立刻马上部署等待我的实测复现”：现授权本轮一次替换生产8080/GPU0–4，保留SSD/20261020，中文user+完整debug+15s独立诊断sink，并5s后台监控30分钟；不代发模型请求、不自动重启。旧的“生产8958/8959保护不替换”边界由本次明确授权覆盖。当前由deployment_receipt代理按身份核对、fsync、正常SIGINT/有界TERM、一次启动和240s ready门限执行，尚未报告部署成功。

历史几十分钟GPU零负载根因未证实，此次交付为证据能力和user终态显示修复；3份实机诊断来自正常请求，kernel_stack权限错误与128线程上限如实保留。不得把原T1 gate改成passed或宣称原死锁已根治。


## 2026-10-21 最终部署收据（当前）

用户最后明确要求立刻部署等待自己复现。00:16:24UTC对旧8958正常SIGINT，约1.7秒退出，无TERM；端口清空后00:16:25.991UTC一次启动r2。新API71839、中文user进程71840，8080 ready；实际maps路径/inode/SHA、manifest、101Python、CUDA_VISIBLE_DEVICES/PSTATE0–4、8080 metrics、NUMA/FT_THREADS未设置、SSD/20261020与原生产参数均核对。没有8192测试上下文限制，未清缓存。

库SHA256：4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0；native提交9bb1d7dcc22f7bea58c3a1cab46fb01b23290858，Python61b70c2d77fca6be163d1b4a046a24ca0ede3031。r2是独立完整包，原生库来自本轮fresh SM75/-j36构建，纯Python显示修正后复用同一库，不伪称二次全编译。原r1/所有失败记录保留。

新生产日志：/mnt/nvme/LLM/0925/logs/user-deploy-stalldiag-20261021T001624289280363Z。server.log/raw.log完整原始debug，user.log中文投影，diagnostics/request-*.json与events.jsonl为独立fsync现场证据，报障需整目录保留。FASTLLM_DIAGNOSTIC_STALL_SECONDS=15，sink真实进程env已核对。生产模型请求代发0，等待用户复现。后台monitor74364每5秒采样30分钟，UTC00:18:12起至00:48:12左右，届时只退出监控，服务debug与请求诊断继续。

完整ready收据：本run/READY-RECEIPT.json、ROOT-READY-REVIEW.json，以及阶段PRODUCTION-READY-r2.json。monitor/LAUNCH-RECEIPT.json与原始资源/事件采样。

验收分层：联合CPU/T0为140项0失败0错误1源码缺库skip；新包两原测试2/2关闭该skip。真实GPU5–9一次两请求完成/取消且抓3份诊断，原粗门禁因native有限收尾progress为false，原结果不改写。发现并修user取消后3条活动复活，最初61项3失败1skip保留，身份hook尾空白解析已修，4项定向0失败0错误0skip（含真实full raw和实际native probe）。最终r2真实CLI en/zh/debug与独立ABI exit0，raw/server字节一致，终态后user活动0，实机新增GPU请求0。

限制：历史长卡顿根因未证实；3快照来自正常请求，入口栈不是当前native用户态栈，kernel_stack读权限错误、128线程/字节和配额边界均真实记录。不能宣称所有死锁已修、无内存泄漏，或以后永不需要复现。每次新修复仍需遵守受控T0/T1。


## 2026-10-21 08:30 生产卡死已实证，当前只读定位

用户报告100↔0及再次空转。原先普通波动不能作为结论：长请求4ff41079的37064新token预填充74.09s，18个完整块累计37.90s、块间空档33.26s。随后21530545...b1216于约08:26:52停在104448/135876，至08:29:53仍不推进，GPU全0，原生forward线程75651约100%单核CPU。独立诊断08:27:07/22/38真实保存3份no_confirmed_progress：native_forward持forwardLocker，后台ssd_export_worker和API条件等待；入口栈不能作当前PC。原日志/快照完整保留本production run。

旧新prefix log debug与checkpoint interval256同值，不能归因新开启debug。98304token恢复逐页日志196607条、diag1252.934ms实存，但不等于33s完整根因；同期Capture累计466.9ms，候选区间为Capture之前同步snapshot D2H/旧对象释放以及全前缀Record。新增诊断热路径性能影响尚未做A/B，不宣称无回退。

监控已记录但实时告警没有及时覆盖当前故障，正在核对raw积压与CPU忙GPU闲规则漏报，不能再声称30分钟监控自动等于AI实时定位。perf_event_paranoid=4，当前无sudo免密，gdb/eu-stack缺失；不改变系统权限或擅自暂停服务。已准备一条2秒99Hz当前CPU线程perf命令，等用户在自己终端执行以取得真实热点；不需重发请求。当前没有改源码、配置、重启、回退、清缓存或代发模型请求。


## 2026-10-21 真实空转：缓存账本性能悬崖已T0复现，修复进行中

当前生产71839未重启，实际卡住线程75651仍保留。21530545...b1216最后推进08:26:52.819到104448/135876；API08:29:59取消后native未返回，后续请求queued。独立3快照已保存，但只是入口栈，不能代替当前PC。当前perf采样普通权限被perf_event_paranoid4禁止，sudo免密检查要求密码；已给用户2秒99Hz采样命令，用户选择会执行但尚未收到完成/输出文件，不伪造已采样。

监控漏警已锁定：从GPU全0开始raw已无积压，113个CPU忙/GPU0样本被CPU<=5%的错误空闲条件排除，不再归咎日志积压。本轮monitor-r2修正正在独立logs目录准备，暂未替换原monitor。

发现既有PrefixCachePageLedger(maxRecords262144)中ObserveL1每页调用TrimInactiveLocked，上限外不可淘汰时每次遍历全表。实际header纯CPU T0(总6.617s、CMake/SM75标记/make-j36/probe全部rc0)已证明：4096次更新在4097条L1时1.432→309.717ms(216倍)，16385条L1时1.292→1513.619ms(1171倍)，16385 durable时1.196→1759.650ms(1471倍)；live/durable全保留、trim0，GPU/model0。原始logs/debug-evidence-stall-ledger-t0-20261021-r1/RESULT.json与header SHA b999ac6d…39be6f保留，不扩大成生产热PC已实证。

生产临界映射强吻合但属于推算：64层每4层full=16full层×K/V×TP4=128物理pool，页长128，物理页记录数近似合计L1有效tokens。最后可读L1从261248(prefill100352)到263296(prefill102400)，跨262144后104448处pool锁持续busy。当前请求本身cacheMISS，前一请求L3 hit98304，因此不成立‘只有SSD命中才卡’；启用后保存/记账仍会走该路径。

当前只在分支修真实T0缺陷：ObserveL1最多检查64候选、key书签恢复，explicit TrimInactive保持完整结果并改单pass；不抬cap、不删除live/durable/lease/quarantine。原生代理实施、独立代理审查，统一CPU语义/性能gate后才fresh构建。没有改当前服务配置、清缓存、回退或代发请求。当前next Forward内部同步也尚未排除，不能仅凭最后完成块误认CPU所在函数。


## 2026-10-21 缓存账本修复CPU阶段通过，尚未构建/恢复生产

见docs/cache-ledger-stall-repair-20261021.md。actual-header纯CPU已复现旧问题并完成5target联合所有权/发布/性能gate，旧全扫309–1759ms降到6.5–8.0ms，原记录全保留。前三个fixture/编译失败原样保存，未降低guard。新本轮生产build即将启动；当前71839仍挂、没有把CPU通过报成实机修好。


## 2026-10-21 09:07 新库构建成功，实机替换进行中

代码checkpoint3ae254c1683aa3ba066c8f0683243f099224fd10，5target CPU联合gate通过。新build/debug-evidence-stall-ledger-repair-20261021-r1/production已配置/编译exit0，make-j36/显式SM75/error0/[100%] target，通过5ABI/依赖/.debug_line/101Python拷贝。新库SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a。

为最快最小构建，从不可变r1树复制旧对象到新目录，CMake按依赖实际只重编qwen3_5.cpp与model.cpp（实际编译进程峰2，因为仅2个变更consumer，不伪称满36个待编文件），重新链接.so。所有未改CUDA对象复用、旧build哈希不动，没有篡改依赖时间戳。来源见build-artifact/IMMUTABLE-SEED-REUSE.json/ARTIFACT-RESULT.json。

CPU时间对照补充限制：旧probe -O2，新gate Release -O3/-DNDEBUG，47/205/219倍仅同输入观测，不作严格修复因果A/B收益。算法每次最多64访问边界与live/durable/所有权/发布回滚语义通过不受此差异影响。原RESULT不改，COMPARISON-SCOPE.json单独纠正；不为数字再增加重复probe。

按用户既有明确部署授权，现在执行旧71839现场保存与一次正常SIGINT，若退出失败立即报告并停，不擅自循环或清缓存。成功后一次启动新库，保留生产SSD/20261020/全部原参数，中文user+完整debug+15s诊断，新run独立。当前尚未报实机修复验收；真实请求等待用户，不代发。


## 2026-10-21 09:10 最终修复版已部署，等待用户真实复现

本轮最小原生修改为include/utils/prefix_cache_page_ledger.h：ObserveL1由每页全表扫改为最多64候选增量扫描，用canonical key书签，不留失效iterator、不调大软上限、不删活/durable/lease/quarantine记录；显式清理保持完整结果且改单pass。代码提交3ae254c1683aa3ba066c8f0683243f099224fd10。新/旧5target CPU语义及观察对照通过，但old-O2/new-O3不同，时间比仅观测对照、不能称严格A/B收益。三个失败因新fixture/编译适配已精确关闭，原始记录全留，不是多次GPU盲重试。

新库已在独立build/debug-evidence-stall-ledger-repair-20261021-r1/production成功配置/编译（SM75、make-j36、error0），复用不可变旧构建未改对象并实际重编2个header consumer，再链接新库。SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a；依赖、5ABI、.debug_line及101Python/source manifest通过。源和master无合并。

生产实际切换：旧71839在01:08:20.326UTC仅一次SIGINT，01:08:20.954UTC正常退出/端口空，约0.628秒，无TERM/KILL。旧卡死proc/native线程/内存/maps/环境/diagnostics清单保存在新run/OLD-HANG-SCENE.json，旧全部raw和诊断未删。perf样本未收到则仍未收到，不包装成已定位当前PC。新实例01:08:20.958UTC单次启动，API139495/中文user139496/launcher139493；8080 ready。actual mapped.so新inode131743932/SHA、全101Python、manifest提交3ae254c1、CVD0–4/TP0–3/draft4/PSTATE0–4/8080 metrics/诊断sink15s/NUMA与FT_THREADS未设置均核对。

保留生产SSD/20261020、quota256GiB/L2 16GiB/checkpoint interval256及全部原生产参数，没有8192测试覆盖，没有清缓存。新日志根：/mnt/nvme/LLM/0925/logs/user-deploy-stallledger-20261021T010819740837480Z，server.log/raw.log完整原始debug，user.log中文投影，diagnostics为独立fsync快照。r2监控规则11CPUfixture通过，原样复用到新run/monitor-r2，PID140878，每5秒/30分钟，01:09:15.609UTC启动至约01:39:15.609UTC（09:39本地）只退出监控，服务诊断仍继续。

验收边界：本轮新库模型请求代发0，用户现在可开始实际复现。CPU已明确修了账本过阈值扫描悬崖，当前生产复发/性能闭环尚待用户；不宣称所有卡死和GPU利用率问题已根治。当前入口栈/128线程/权限/配额限制原样，实时告警按可信来源区分不确定阶段，不替代故障根因。

原始收据：本phase joint-cpu-r1-verified/RESULT.json及COMPARISON-SCOPE.json，build-artifact/ARTIFACT-RESULT.json，PRODUCTION-READY.json；生产run/READY-RECEIPT.json与ROOT-READY-REVIEW.json，monitor-r2/ACTIVATION-RECEIPT.json。阶段Git仅当前feature分支本地保存，不push/reset/clean/master合并，57项历史删除继续未暂存。


## 2026-10-21 09:20 master对照与监控保证边界（只读复核）

用户质疑本轮GPU不稳定与master差异。已实际git show master5aeae878确认：默认ledger cap262144、ObserveL1末尾full trim、无候选时每次全表扫描以及Qwen onRecordPage调用路径在master也存在。因此已T0证明的算法缺陷不是9bb首次引入；但当前真实热点未取得、相同请求/缓存/环境/编译设置性能A/B未做，不能据此排除本轮退化或责怪用户。

当前分支相对master新增debug热路径：原生diagnostic registry mutex/每operation开始结束对象/时钟/TID、首次入口backtrace/dladdr、读端短持锁拷贝，以及每秒容量采样。它们有实际开销；短图片功能实测不代表长上下文/并发/性能无损验收。master未观察到该现象的原因当前未证实。当前产品源码未进一步修改，不启停、不新发模型请求。

当前monitor140878已live核对至09:19:55仍success，每5秒，约09:39到期，仅落盘无external notifications。CPU热/GPU零旧漏警规则已修并11fixture过，日志来源旧/积压则分类source_unreliable；不保证对话自动通知、不把记录能力说成所有故障根因必可还原。独立watchdog15s无真实进度写诊断，仍有thread/byte/权限和预算边界。

新139495的两个用户请求均已有normal native_closed/API ok；最后请求09:17:13完成、复用135168tokens、nativeavg86.436tokens/s，当前0GPU为请求结束后idle。两条新请求不能替代长期或同条件A/B验收，更不能证明之前全卡0/卡死已完全消除。原始raw与monitor样本可核对。只读对照报告MASTER-COMPARISON.json由native审查代理提供，旧所有证据不改。


补充时间范围：上节“idle”仅指09:19:55监控样本；后续只读09:20:29 raw已见第三用户请求858794bc…75b7400d在decode，L1复用139264、未缓存2658、原生窗口86.973tokens/s，尚未据此宣称长期性能通过。任何当前状态必须带实际样本时间，不能将已过时idle描述当持续现场。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
