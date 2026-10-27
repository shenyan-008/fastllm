> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

# 请求推理每秒状态与启动 OOM 交接（2026-10-20）

记录时间：2026-10-20T03:08:12.808738+00:00。本文件覆盖旧文档中的“当前现场”“最新构建”“自动部署”等历史指针；旧原始证据和正文不改写。用户已结束当前代理的实现与调查，仅授权更新文档、留痕和交接。不得把此文当成部署、回退、重建、清缓存或GPU操作授权。

## 1. 用户最终要求与当前停止点

- 每秒显示只用于**推理请求**：请求准备、排队、SSD查询/读取/导入、图片读取/预处理/编码及后续embedding/合并、预填充、解码。部署加载和warmup保持原日志，不自动逐秒刷屏。
- user必须是debug/raw严格显示子集：共同底层/Python采集产生事实；user只筛选字段、改标签和终端着色，不另计时/计数/采样/推算/补值。raw保留完整事件、来源、ID、native handle、seq和单调时间；启动日志保持原样，日志不写ANSI。
- 用户提出可用旧版/当前master作基准；**尚未选定具体回退目标/基准方式，也没有执行切换、reset或master合并**。不能自行把反问视为指定某个提交或授权GPU启动。
- 用户最后要求换AI。当前代理已停止继续代码修复/诊断，只做本次文档；静态审计代理已中断，其他子代理已完成。新AI先只读核对，再由用户决定下一项。

## 2. 只读核对的现场与版本

现场核对：2026-10-20T03:03:27.346315+00:00（11:03:27 +08）。证据 `logs/handoff-inference-20261020T030326904299Z/CURRENT-SNAPSHOT.json`。

| 项目 | 当前事实 |
| --- | --- |
| 唯一源码目录 | `/mnt/nvme/LLM/0925/fastllm` |
| 当前修复分支 | `fix/request-phase-heartbeat-20261020` |
| 代码检查点 | `03a74c9a929e5d1a1b5de1725a16cfde8db00492` |
| 文档更新前HEAD | `978d3858a5121b12fb50e042e5c99e48269e29df`；此次后续HEAD仅文档，读git log确认 |
| master | `5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d`，本窗口未修改/合并 |
| 工作区历史状态 | 57项 `evidence/ple-ssd-20261001/` 跟踪删除；本窗口不恢复/删除/暂存/混入提交。文档前无其他未提交改动 |
| 最新构建 | `/mnt/nvme/LLM/0925/build/inference-only-heartbeat-20261020T024449387374Z` |
| 最新库 | 上述目录 `/tools/ftllm/libfastllm_tools.so` |
| 本次重核库SHA256 | `705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3` |
| 当前服务 | 无 `ftllm.cli server` 进程，8080不监听；此文档阶段没有停止服务，退出原因不据此推断 |
| SSD目录 | 用户指定 `/mnt/nvme/LLM/0925/SSD/20261019`；已积累数据，**不是空目录**，不得重建/清空 |
| 控制日志 | `SSD/20261019/v4/control.log`，68,973,019,136 B（64.2361 GiB），物理占用68,973,035,520 B，非稀疏 |

历史master库位于 `build/master-release-20261019T232533615525Z`，历史收据SHA `518076d2d8cf3d74947bae1631bde89fad0f13e7ffc5fdf6ffffc48c675fb482`。本次未重新核验该旧库，不能把它写成当前已部署或保证能打开现有64GiB缓存。旧master的成功启动是历史事实，不是当前缓存状态的基准结果。

## 3. 已实现、验收范围与明确缺口

代码链（全部保留，没有回退/删除）：

1. `0c97b019`：请求每秒phase_status原始事实与严格user投影。Python准备阶段独立线程，native复制状态独立线程；包含取消/输出背压/复用句柄按public ID注销保护、真实阶段和完成计数。
2. `1123e040`：代理错误扩展了启动每秒观测，加入startup_status与native warmup子阶段回调；用户随后明确拒绝部署刷屏。这一历史实现仍在代码中，不得误说完全revert。
3. `03a74c9a`：最小纠正：server不再把推理observability环境传给startup reporter；启动观测默认明确off，不继承user/debug。**当前部署不会自动打印startup_status**，请求每秒状态保留。原有用户主动选择的legacy `--startup-progress ndjson` 行为未擅改。
4. `978d3858`：上次交付文档；本次交接后仅增加文档提交。

最新一次联合CPU：77项、零失败、零跳过。模块：startup14/request11/preparation6/projection29/terminal8/P-State9。新增边界用真实server入口+真实startup reporter+CPU假加载，验证off/user/debug均不启启动线程/输出且原加载文本逐字保留。已有真实一秒无回调请求状态、raw字段来源/原值/事件顺序/无ANSI、工具先于完成等检查通过。

最新构建：全新目录、后台 `make -j36 fastllm_tools`、显式SM75、退出0、`Built target fastllm_tools`、error行0。165项打包文件与源码一致、依赖无缺失、实际库仅SM75。证据 `logs/inference-only-heartbeat-20261020T024449387374Z/{JOINT-CPU-RESULT.json,BUILD-RESULT.json,ARTIFACT-ACCEPTANCE.json,FINAL-DELIVERY.json,joint-cpu.log,production-build.log}`。

**这些不构成实际模型部署成功或推理验收。最新版本用户启动仍卡住/内存上升，未ready，未收到用户新版本推理请求。推理每秒状态尚未完成真实客户端验收；OOM、原请求卡死、输出/并发/长期内存/性能无损均未闭环。** 早期0c批次还有一次4个错误子用例失败后局部修正复验，以及两个源树无库的native context用例未执行，不能用最新77项覆盖成历史全部通过。

## 4. 启动失败的已确认事实与最强待证路径

### 已确认

- 用户PID563449于10:08:59启动，在10:13:37被内核global OOM杀死。原文 `anon-rss:60862836kB`，swap耗尽；整机RAM约62GiB。原始内核证据：`logs/warmup-stall-inspect-20261020T021354051262Z/exit-inspect-1.log`。日志末尾max-batch prefill不能自动等同于实际卡点。
- 用户启动PID664807的原始记录 `logs/user-deploy-20261020T024153610396520Z/raw.log` 显示真实阶段为 **`warmup:runtime_buffers`** 持续约133秒，RSS约47.7–48.6GB，MemAvailable下降至454,270,976B。该进程最终退出原因本次未重新查核，不把它写成另一个已证OOM。
- 最新仅推理版本失败启动原始日志：`logs/user-deploy-20261020T025324021127163Z/raw.log`，末尾同为max-batch sampling prefill，未ready。
- `control.log` 是v4**权威二进制缓存记录/对象载荷**，不是可随意删除的服务文本日志。文件约64.2GiB是真实物理占用。只取过前/后64KiB，未整体读入、修改、截断或清空。
- `src/utils/disk_prefix_cache.cpp:6775` 的 `RebuildIndexBareLocked` 调 `prefix_v4::ReadWholeFile`，随后才 `ScanControlLog`；`src/utils/disk_prefix_format_v4.cpp:882` 实现用 `std::string.assign(istreambuf_iterator...)` 整体读文件，后续还有每record/对象payload复制。**这是确定的无界重建内存缺陷**，大于整机RAM的日志无法安全走该路径。
- `Open` 在initialized空、catalog_schema不是2或meta.log_bytes与文件大小不同等条件下自动重建；StartPrefetch/Ensure打开store处于runtime_buffers路径内。
- `git diff master -- src/utils/disk_prefix_cache.cpp src/utils/disk_prefix_format_v4.cpp` 为空；上述缺陷master同样存在，不是请求心跳代码新增。

### 尚未确认，不能冒充根因闭环

- 尚未读取并核实本次catalog的initialized/catalog_schema/log_bytes，不能声称已证实当前必走重建分支。审计在用户要求停止时中断。
- catalog.sqlite3约14.4MB，WAL约9MB；只读核对必须考虑WAL。`immutable=1`会忽略WAL，不能用它单独证明水位落后。不得调用生产 `Open/RebuildIndex` 只为探查，因为它会改索引甚至截断被判为torn的尾部。
- 没有取得本次分配栈，也没有CPU有界重建复现或修复。没有证明64GiB日志为何累积、哪一次具体分配导致所有启动故障。
- 第二次启动PID664807期间，02:46:27 UTC启动了代理自己的-j36新构建，和其02:41–02:47运行重叠，**存在主机内存竞争的混杂因素，未量化影响**。首次10:13 OOM发生在该构建之前，不能把所有故障只归咎构建，也不能抹去并发构建的影响。原始时序 `logs/handoff-inference-20261020T030326904299Z/BUILD-TIMING-FROM-ACTIONS.json`。
- perf此前受权限拒绝，gdb/py-spy等不可用；不要反复重试相同被拒路径，不改sysctl/驱动。

已产生的只读证据：`logs/oom-live-20261020T025850785042Z/`，其中 `confirmed-path-4.log` 为整读重建代码，`control-readwhole-exact.log` 为ReadWholeFile实现，`baseline-recovery-1.log`为空diff，`control-head64k.bin`/`control-tail64k.bin`为有界原始样本。此处未有产品修复、未运行原缓存恢复探针。

## 5. 原推理卡死是另一未解决问题

旧用户PID228278在图片vision_encode_end之后原生事件停住；L2 incomplete/SSD MISS，图片HIT与冷MISS都发生过，后续请求只剩5秒Python callback。host snapshot显示一个CPU线程忙转、GPU利用率0。不能直接归因L2、图片cache或现在这个启动OOM。

证据：`logs/user-deploy-20261020T001128811980719Z/raw.log`，`logs/stalled-request-timeline-20261020T012146285743Z.json`，`logs/stall-host-snapshot-20261020T012155497239Z.json`，`logs/stall-static-audit-20261020/`。本批补阶段边界是为了可见性，没有改锁/调度/计算，不应宣称已修死锁。

## 6. 执行纪律与已确定参数

- 推理/GPU实测永远用户发起。不得自动启动服务、发warmup探针/请求、重启、回退、复位GPU、换卡、清缓存。旧LIMITS中的自动部署授权已被后续指令覆盖。
- 不在master改代码；现有修复分支保持。禁止根目录新增源码/运行文件夹；源码仅fastllm，构建仅build新子目录，日志/报告/命令仅logs，实机输入仅测试目录，启用缓存仅SSD。现存历史证据不迁移/覆盖/删除。
- 每次行动先写logs/actions.jsonl并持久化，记录失败停止；历史日志已有格式/缺口，不能补造原始事前记录或宣称从无遗漏。
- 构建后台、-j36、显式-DCMAKE_CUDA_ARCHITECTURES=75，一目录一构建；不得原地覆盖运行库。不要在已受内存压力的用户启动期间并行高内存构建。
- 最小改动、一批实现、一批合并非冲突的验收；通过不无故复跑；阶段汇报与中文本地提交。失败/无进展立即说清，有需用户拍板的停下来，不擅改范围。
- 日常DIRECT_IO默认0/未设置允许页缓存，仅用户明确的开发物理直读测试设1。配额默认256GiB、v4、checkpoint256/jobs8、多模态受支持路径启用、P-State5/5/5/5；SSD目录用户指定。当前命令L2 off，FP8 KV、batch8、image2g、gpu ratio0.96、TP0–3/draft4均为用户配置，不擅改。
- 若用户要部署命令，直接给完整终端命令、每参数一行，不给脚本或只有链接。最新**未保证启动成功**的完整命令保留在 `logs/inference-only-heartbeat-20261020T024449387374Z/DEPLOY-COMMAND.txt`；它使用用户SSD/20261019和本批最新构建。此文不要求或授权执行它。
- B21 20K/s是历史尚未关闭目标，当前用户优先仅推理每秒显示及启动故障；不能自动恢复大规模性能探索，也不能把热缓存指标当物理SSD结果。

## 7. 当前代理的范围错误与经验（不推给用户）

1. 把推理每秒显示误扩展为部署startup_status，造成用户不需要的刷屏和返工；已以03a纠正默认绑定，保留历史证据。
2. 仅CPU/产物通过即多次给新部署命令，虽说明OOM未解决，仍没有交付可用启动，用户承担了重复失败成本；不能把77项通过称为部署成功。
3. 最初聚焦max-batch最后一行而未及时核对控制日志大小/整读恢复，推迟了有效诊断；后取得runtime_buffers原始阶段与64GiB事实才形成具体路径。
4. 在用户部署运行期间启动过-j36构建，存在未量化的内存竞争；以后先隔离资源，不能把混杂的内存数据当单一分配证据。
5. 启动raw早期Python→native序号切换出现seq回到1（用户贴出），没有实现pre-ready全局唯一递增保证；现在启动自动输出已关，不得日后未经授权再开启并称序号验收完成。
6. 经验/文档要在阶段同步落盘，不得等用户提醒；本次交接是当前真实时点补充，不冒充此前已记录。旧EXPERIENCE的17项历史问题继续有效，不因本批提交而抹去。

## 8. 下一AI第一步

只读核对分支/master/状态、最新库SHA、端口/进程、SSD control.log大小和原始证据；有差异先报。读本文件、AGENTS、LIMITS最新追加、合同最新交接指针、根EXPERIENCE末尾。

用户需决定的工作尚未发生：按哪个保留旧版/master做基准，以及是否授权修复v4有界索引重建。不要自行reset/cherry-pick/合并、重启原64GiB缓存或清缓存来“验证”。如果后续获授权修存储，先用有界CPU/T0证明重建内存与数据/损坏/torn-tail/事务语义，再构建；所有GPU启动仍只用户执行。对现有用户缓存只读检查，禁止把Open/RebuildIndex当只读API。
