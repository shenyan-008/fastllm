> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-21 当前：账本修复版已实际部署，待用户复现验收。** 源码3ae254c1，[修复与证据](cache-ledger-stall-repair-20261021.md)。8080/API139495、中文user139496，库SHA d1a88100…40fb489a；新build/debug-evidence-stall-ledger-repair-20261021-r1/production。原71839卡死现场已存，单次正常SIGINT退出，保留SSD/20261020。新日志logs/user-deploy-stallledger-20261021T010819740837480Z，完整debug/raw/user/diagnostics；监控140878每5秒，至09:39左右只停监控。CPU已复现/修复账本超限重复全表扫，5target所有权/发布/回归通过；当前未代发模型请求，不把startup ready报成旧卡死已实机闭环。master仍5aeae878、57历史删除未暂存。下文均为历史阶段。

> **2026-10-21 当前生产故障，修复CPU验收已通过：** 生产71839仍卡在原生CPU线程，未替换。缓存账本超限全表扫描已actual-header T0复现并完成5target回归；[修复证据](cache-ledger-stall-repair-20261021.md)。下一步新目录SM75/-j36构建，不把CPU通过当线上恢复。监控126018已运行，当前热PC采样仍待用户；master5aeae878不动、57历史删除不暂存。下文旧“等待复现/已部署”状态保留历史。

> **2026-10-21 当前已部署并等待用户复现：** [停滞诊断修复与验收](debug-evidence-stall-20261021.md)。完整运行包build/debug-evidence-stall-20261021-r2，native9bb1d7dc/Python61b70c2d，库SHA4b8d8aa7…bccf7a0；生产API71839/中文user71840，8080 ready、GPU0–4。保留SSD/20261020；debug/raw/user与独立diagnostics在logs/user-deploy-stalldiag-20261021T001624289280363Z。监控74364每5秒/30分钟（08:48左右只停监控，不停服务），生产模型请求由用户发起，本轮代发0。原T1失败保留，native有限收尾与user复活已分开，真实raw定向关闭；历史几十分钟GPU零负载根因待复现。master仍5aeae878，57历史删除未暂存。下文为历史阶段。

> **2026-10-21 当前修复：** [活跃请求停滞诊断](debug-evidence-stall-20261021.md)。用户已批准修复/fresh build/实测；本轮补原生实际等待点与独立watchdog，不把“无进度”冒充根因。新build/debug-evidence-stall-20261021-r1与GPU5–9/18081短T1，保护生产8958/8959和8080/SSD20261020。完整实现后联合CPU→新构建→最多两短请求；当前实现中，未验收。

> **2026-10-20 用户授权已实际部署：** [新版本部署与监控](debug-evidence-deployment-20261020.md)。23:48:55 ready，8080/server284807/colorizer284806，实际新production库d28cc597…94e7d、native5a4b2d04/Pythonb8e46241已核对。中文user与完整debug日志新目录user-deploy-debugrepair-20261020T154610621587450Z-284801；独立5秒/2小时监控。只启动一次，未停止旧服务（启动前已无服务），未发推理请求，断连实机验收待用户；master未改。下方历史“未部署”状态已过时。

> **2026-10-20 最新交付：** [断连事实源与终态修复](debug-evidence-repair-20261020.md)。新build/debug-evidence-repair-20261020-r1/production已成功，SM75/-j36，库SHA d28cc597…94e7d；native5a4b2d04/Pythonb8e46241。联合失败已定向关闭、独立复核29项及新库依赖2项全过，en/zh/raw无损。中文/英文部署脚本在logs/debug-evidence-repair-20261020-r1/deployment，未执行，由用户切换实测。当前旧服务未动、master仍5aeae878，57项历史删除未暂存；真实GPU/客户端超时/插件源码归责未验收。下面均为历史阶段。

> **CPU阶段更新：** 联合119项首轮3项未过已修正，受影响22项复核全过；实际raw回放无损，尚1项新native库依赖检查待构建后验证。新构建下一步；未部署、未发请求。详见debug-evidence-repair文档与CPU-ACCEPTANCE.json。

> **断连收尾修复候选：** [事实源与生命周期修复](debug-evidence-repair-20261020.md)。两个真实请求已证明abort后幽灵心跳和伪容量不可用；完整候选与联合用例已准备，正式联合验收/新构建待执行，无部署，运行服务不动。不能把插件改写前缀问题说成缓存数据丢失。

> **最新直接原因已定位：** 前762token相同，模型说明由真实模型名变成v1编码路由串，增加238token；同图摘要一致，后续token按238偏移完全相同。该变化使2048起的旧检查点无法命中。优先查用户插件提示词注入，不能归责官方Harness。内存耗尽未获证据；FastLLM断连后伪容量不可用仍需修复，候选和测试未统一验收/构建。用户要求先总结，暂停新增改动。

> **现场续记：** 用户侧/外部已有新服务PID167197，8080再次LISTEN；原63019的请求分析限于旧进程日志。助手未启停。最新依据见8dd57a67调查文档“后续只读现场更新”。

> **8dd57a67现场：** [缓存MISS与断连误报调查](cache-miss-8dd57a67-20261020.md)。请求开始全MISS尚未定位，优先核查多模态/配套状态快照；21:20:49.816已记录断连abort，随后三层不可用是观测注销后旧心跳误报。后续PID63019/63020消失、8080无监听，助手无启停。已有raw快照与SHA，本轮仅只读调查。

> **特定故障核对补充：** 连续对话后三层MISS、几十分钟GPU零负载，现行日志可记部分症状但根因链与等待现场不完整；运行日志明确缓存详细级别仍info，独立于请求观测debug。见诊断能力自审文档“特定故障”节；本轮仅只读核对，无产品/运行改动。

> **2026-10-20 最新自审结论与范围纠正：** [Debug诊断能力核对](debug-evidence-audit-20261020.md)。当前运行日志仅部分满足还原现场/根因分析/修复验证，存在收尾伪容量不可用、SSD时间口径、阶段/采样时间与异常生命周期缺口。用户强调仅核对，已停止进一步产品改动和构建；12个未验收候选源码修改保持未暂存，不能宣称修复完成。master仍5aeae878，运行6项受保护文件SHA/inode均一致，无启停/新请求。下方均为历史阶段。

> **2026-10-20 用户实测准确性核查：** [9b4b9dca计量核查](request-metric-accuracy-9b4b9dca-20261020.md)。主要token/30项速率复算一致，但SSD恢复耗时标签、收尾伪“容量不可用”、最近块速度口径和容量快照刷新存在已确认缺口，未修复；不能宣称全部显示准确。仅日志/源码核查，无新请求或产品改动。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

> **2026-10-20 首批修复已交付（未部署）：** [实现、验收与构建收据](inference-status-capacity-repair-20261020.md)。主实现 742a2fda，修正 777f0cb9；CPU/T0 范围通过（首轮夹具失败与定向复核均保留），新 build/inference-status-repair-20261020-r1 构建/165 文件/SM75/依赖/ABI 通过。库 SHA256 4d7a66bb…3dd75102。8080 最近无监听，本轮无启停/推理；真实 GPU/性能待用户实测。下面横幅为历史阶段。

> **最新构建状态：** 首次构建 private store 访问失败已修正为公开只读 getter（777f0cb9），定向 T0 通过，后台续编译中；未部署、8080 最近无监听。首轮失败原始证据保留。

> **2026-10-20 首批修复接续：** [推理状态与容量修复](inference-status-capacity-repair-20261020.md)。代码 742a2fda，CPU/T0 67 项已有通过证据（首轮两项夹具失败、定向复核通过）；新目录后台构建中，未部署；旧现场以下保留历史。

# 推理每秒状态与有界重建：完整交接（2026-10-20）

本文是当前唯一接续入口。上一份 master 基准交接与请求观测交接保留历史，不再代表当前现场。

## 1. 接手先读

1. 本文。
2. [新窗口提示词](inference-per-second-next-window-prompt-20261020.md)。
3. [feature 文档：实现与证据](inference-per-second-20261020.md)。
4. `fastllm/AGENTS.md`、`LIMITS.md`、`AGENT_HANDOFF.md`、`TASK_STATUS.md`。
5. `/mnt/nvme/LLM/0925/EXPERIENCE.md` 末尾 2026-10-20 记录。

## 2. 当前现场（只读核对清单）

| 项 | 值 |
| --- | --- |
| 源码 | `/mnt/nvme/LLM/0925/fastllm`，分支 `feat/inference-per-second-status-20261020` |
| HEAD | `765bbe40`（最后一次代码提交 `5d002511`），基于 master `5aeae878`（master 未改） |
| 工作区 | 仅 57 项 `evidence/ple-ssd-20261001/` 历史删除，未暂存 |
| 构建 | `build/inference-per-second-20261020T043919174159705Z` |
| 库 SHA256 | `3ce5aa795a963f8ce325f236dd981a21da91349e4751b3734c521396663a1599`（112,827,128 B） |
| 服务 | 8080 LISTEN，GPU0–4 已加载（最近观测 pid 1170079，**以只读核对为准**） |
| 新缓存 | `SSD/dev-20261020T054632Z`（约 516 MB） |
| 旧缓存 | `SSD/20261019`（65 GB）用户已同意舍弃，**未删除** |

## 3. 分支与提交

| 提交 | 内容 |
| --- | --- |
| `22a95e4a` | 每秒状态显示（native/python 分源、不合并） |
| `87e71268` | 时间戳 + CPU/内存/GPU 采样 |
| `51099ee3` | `--user-log` 用户视图独立落盘 |
| `8c0777a8` | v4 重建改有界流式（`ControlLogReader`） |
| `402fd3fa` | 元数据上限写入/读取对齐 |
| `5d002511` | 文档 + 重建失败带 `record@offset type seq` 上下文 |
| `3305b475` | 全新缓存实机验证记录 |
| `9965204d` | 关闭旧缓存遗留项 |

## 4. 已实现与验收

- **每秒显示**：请求活跃期间每秒至少一行；空转也打印（`0 events`）；一秒内多条全部输出，不去重不合并；行首时间戳（logger 本地时间 / native `timestamp_utc`）；进程 RSS、主机可用内存、load1、GPU 利用率、显存。
- **user/debug 关系**：`server.log`/`raw.log` 始终 debug 全量；终端与 `--user-log` 是 user 投影；user 只复制原始字段。
- **CPU 验收**：`test_user_observability_projection.py` 42 项、`test_terminal_colorizer.py` 8 项、`test_request_progress.py` 5 项全过，1 skip（原生探针未提供）。
- **真实 raw 回放**：208 条 progress → 208 条 user 行，source 顺序一致。
- **有界重建**：合成 2.1 GiB 日志峰值 RSS 4470 MB → 377 MB；生产日志 9,694 条扫描 379 MB。
- **元数据上限**：写入侧曾允许 >1 MiB、读取侧拒绝，导致 `seq=1722` 报 `v4_record_length`；已对齐，离线可解码 9,694/9,694 条。
- **实机**：新空缓存上 text_long 3.72 s / cached 5248；`测试/3.png` 输出正确；`user.log` 正常。

## 5. 未闭环

1. **多次请求后 SSD/L1/L2 缓存突然失效**：未定位、未修复。已知零散线索：`no_published_checkpoint`
   出现时 catalog 里其实已有 checkpoint（5248/4736/2688/2048）；近期日志有 L1 命中、也有 MISS；
   没有 `invalidat*`/`evict*` 记录，也没有“同一前缀 hit→miss”的连续证据。需按 T1 做受控复现。
2. **缓存剩余容量显示**：底层支撑已核实——SSD 用 `CapacityStatus()`（limit/physical/live/garbage/phase/
   live_checkpoints，现成）；L1 用 `manager->maxPages` 与 `FreePageCount()`；L2 容量有
   `Qwen35L2HostKVPoolLimitBytes()`，已用计数 `Qwen35SpillStats.poolBytes` 受
   `FASTLLM_PREFIX_CACHE_SPILL_STATS` 开关控制。尚未实现，等用户定 L2 走开关还是补 getter。
3. 117K/256K 长上下文性能与 B21 目标未验收。
4. 旧缓存服务侧 `v4_record_length` 与离线探针不一致——用户已决定关闭，不再追；诊断上下文保留。
5. 旧缓存目录 65 GB 是否删除未定。

## 6. 边界与禁令

- 不改 master、不 push/reset/clean、不恢复/暂存 57 项删除。
- 不删除旧缓存与历史证据；如要释放空间需用户明确同意。
- GPU 启动与真实推理默认由用户发起；本轮用户口头授权过部署实测，下一 AI 不得据此自动启停。
- 构建只进 `build` 新目录/既有目录，`-j30` + 显式 SM75；日志只进 `logs`；实机输入只从 `测试`；缓存只在 `SSD`。
- 能后台执行的必须后台，不占用用户会话。

## 7. 关键路径

- 证据目录：`logs/inference-per-second-20261020T043919174159705Z/`（`raw.log`、`user.log`、`server.log`、`typescript.log`、`deploy.sh`、CPU 测试输出）
- 新缓存运行：`logs/dev-deploy-20261020T054632Z/`
- 有界重建探针：`build/host-probes/stream-scan-20261020/probe`（`gen/old/new/replay` 四种模式）

## 8. 本轮的错误与教训（不推给用户）

- R26 留痕滞后：多次等用户提醒才补 actions/经验/交接；必须每阶段结束立即写。
- 写读上限不一致：元数据写入允许到记录上限、读取限 1 MiB，全量重建必失败；上限必须同源。
- 结论越界：曾把离线探针通过当成服务可用；也曾在未跑服务侧的情况下宣称重建可用。必须以服务侧日志为准。
- 旧缓存问题：先把“数据残尾 + 无界重建”讲成代码版本差异，后经实测纠正；归因必须以代码与数据为准。

## 9. 下一 AI 第一步

只读核对第 2 节所有项；读本节列出的五份材料；确认服务是否仍在跑、8080 是否被占用。不要为“证明接手”重跑基准、重建库或启动模型。随后由用户指定方向（长上下文验收、旧目录处理、或新需求）。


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
