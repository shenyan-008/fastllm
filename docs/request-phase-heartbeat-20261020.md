> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

# 请求全阶段每秒状态修复（2026-10-20）

代码检查点：`0c97b019`，分支 `fix/request-phase-heartbeat-20261020`。唯一源码仍为 `/mnt/nvme/LLM/0925/fastllm`，master 保持 `5aeae878`，未自动合并或部署。

## 已实现的范围

新增 debug/raw 事实事件 `category=progress event=phase_status`，user 仅复制其字段。Python 准备阶段由独立线程每秒观测，不依赖 asyncio 回调；native 由独立线程观测已注册公开请求。覆盖消息/媒体准备、SSD lookup/read/import、Vision 编码后 executor 恢复、文本 embedding、特征合并、位置准备、实际 forward、草稿状态追加、预填充/解码及 scheduler 等待。

`phase_elapsed_ms` 为当前阶段经过时间，`idle_ms` 为距上次明确阶段/完成计数更新的时间，不是GPU空闲检测，也不是完成百分比。只有实际已完成的计数才记录 `completed_tokens/total_tokens`；不可用时为 `unknown`。原 tokens/s 计量公式未修改。

Python 定时器在 native 注册前关闭；native 不持有模型/context指针，临时 ResponseContext 析构不结束真实句柄。注销携带 public ID，防迟到清理删除复用句柄。输出在状态锁外完成，取消/Finish 不等 stdout；已在写的快照可在取消后完成，但保留原身份、generation及观测时间，不伪称严格零尾事件。off 不启动观察线程，未注册的 warmup 不输出心跳。输出管道本身阻塞时不能承诺终端仍准时显示。

## 本次一次联合 CPU 验收

证据根：`/mnt/nvme/LLM/0925/logs/phase-progress-fix-20261020T013307419007Z`，所有操作先写 `logs/actions.jsonl`。探针在全新构建子目录经后台 CMake、SM75、`make -j36` 编译，off/user/debug 三模式全部通过，包括真实一秒无回调、并发、计数、未注册静默、复用句柄和 stdout 饱和清理时限。

Python 联合收集85项：实际执行83项（两个 native context 测试因源码树没有动态库而未执行）；原首轮4个上下文错误子用例报错，堆栈为成功收尾访问未赋值的 `usage`。修正为仅成功分支执行成功收尾后，受影响的错误处理/usage10项一次复验通过；其余已通过项未重复运行。原失败记录完整保留，不改写为首轮全过。3项生命周期/多模态边界静态控制通过。原始 raw保留、加载透传、无ANSI、工具事件顺序、user字段来源和原值、既有推理API等检查属于本次范围。

## 当前限制与交付边界

此前用户请求在 `vision_encode_end` 后停住，CPU线程忙转、GPU利用率为0。图片缓存HIT和冷MISS均出现过，不能认定L2或图片缓存是根因。当前无 native 堆栈证据（perf被系统权限拒绝），本次补充可见边界，未修复或证明解决该卡死。不得自动改锁/调度/模型计算或声称没有其他问题。

本次未更改缓存默认值、L2、SSD目录、模型、GPU映射、预填充/解码算法；未发起GPU请求、未启停服务。用户实机请求仍只由用户发起。生产构建路径为 `/mnt/nvme/LLM/0925/build/request-phase-heartbeat-20261020T015356058857Z`，构建在后台进行；构建完成和产物验证另记实际收据，不以CPU验收替代实机验收。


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
