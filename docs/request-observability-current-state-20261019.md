> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

# B21 当前现场、真实物理直读结果与接续入口（2026-10-19）

> 2026-10-19：当前已接受代码、配置、测试和文档已提交并合入本地 master；仅 Git 操作，运行服务未变。主线目录与回退检查点见[合并记录](request-observability-master-merge-20261019.md)。

> 默认策略：日常运行关闭O_DIRECT、允许系统页缓存；未设置变量等效0。开发物理直读测试才显式选择1；用户部署入口无参数强制0，--direct-io才为1。本次未变更运行中服务。

最后文档核对：2026-10-19T09:21:35.499951+08:00。本文汇总现有证据，不取代请求观测基础合同，不增加任何执行授权。新窗口只读核对后等待用户指令。

| 项目 | 已核验的状态 |
| --- | --- |
| 本地主线源码目录 | /mnt/nvme/LLM/0925/fastllm-master-b21-20261019；master |
| 已构建来源目录 | /mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019（保留） |
| 合入源 | fix/b21-physical-direct-io-20261019，9207bc9c；master HEAD以git log为准 |
| 实际构建运行时代码 | d380bf35fde1ea5e535041161ec2f731ea437adc；后续文档提交不改变运行时代码 |
| 两项保留优化 | 10f167b2发布身份借用；005f059a减少完整载荷复制 |
| 构建目录 | /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019 |
| 实际安装库路径 | /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so |
| 安装及加载库SHA256 | 85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1 |
| 最近核验服务/监控 | native110577；monitor110595；8080 ready；KV818688；需接续时只读重查 |
| 直读开关 | FASTLLM_PREFIX_CACHE_DIRECT_IO=1；4096对齐；失败不回落buffered |
| 请求 | a3b171edef4b4060a1661f481a700d33；由用户发起，status=ok，输出206token |
| 真实物理SSD→L1恢复 | 124928token，18273.477tokens/s，总6836.575ms |
| 构成 | read3072.102ms；import3762.212ms，包含publish1816.024ms |
| 物理证据 | io_mode=direct；1262次；direct/proc/NVMe均4800638976B |
| 20K判定 | 未达：同规模须≤6246.400ms，仍需减590.175ms |
| 无退化判定 | 尚未证明：没有同条件完整物理A/B，不能承诺所有性能零代价 |
| 历史热缓存数据 | 19728.365及22690.640仅作历史观测，不计物理SSD验收 |
| 操作边界 | 实测永远用户发起；助手不代发、不因启动故障或无数据自行回退 |

实际服务参数仍是TP0–3/draft4、fp8 KV、SSD根SSD/qwen38-observability-off-compat-20261016、原端口/模型/线程和发布事务；直读只针对v4记录读取，SQLite/catalog和控制日志扫描保留原行为。新进程首条L3请求才是已记录的物理恢复样本，不能用后续L1速度充数。线程累计disk/extract忙时不作墙钟，嵌套publish/commit不重复加总。

记录级110控制和36区间控制通过，数据/错误/FD/对齐/禁止回落已验证；不等于完整模型语义、预填充/解码/并发/写盘/长期内存全部验证。direct字符串内整理可能增加CPU，默认buffered路径保留且字节/错误一致，未单独重测全项性能。

## 留痕和恢复依据

- [直读实现、部署和实测细节](request-observability-physical-direct-20261019.md)
- [全部本轮证据路径/SHA清单](request-observability-physical-direct-evidence-20261019.json)
- [操作与错误留痕台账](request-observability-actions-ledger-20261019.md)：包含擅自提前回退、重复启动故障、缓存口径错误和日志格式缺口。
- [新窗口接续提示词](request-observability-next-window-prompt-20261019.md)
- 原始数据：/mnt/nvme/LLM/0925/logs/b21-physical-direct-preparation-20261019T084940803083/；user-request-1-result.json、user-request-1-events.jsonl、raw.log、resource-samples.jsonl、CPU/BUILD-RESULT、完整launch/env/pids/ready均保留。
- 行动总账：/mnt/nvme/LLM/0925/logs/actions.jsonl；已知79行非标准JSONL、1行不能完全分段，另有早期未先留痕的源码读取。不能声称历史无缺口。原字节和派生审计在logs/b21-direct-git-delivery-20261019T091428891068/，原日志未修写/补造。
- 根EXPERIENCE.md是本题经验追加主记录；工作树同名文件有当前指针。原权威目录fastllm-pstate-accesslog-silent-20261015保留未采用实验源码，不能据其HEAD构建当前生产库；该目录文档入口已指向此处。
- 本地恢复保留：ddbeb644为O_DIRECT前两项优化候选；d1898d4c为f948e5b7运行时代码的文档检查点。历史19.7K只在热缓存条件下成立，不命名为物理最快保证。checkpoint标签以git tag列表/本次完成收据为准，不自动执行回退。

本轮后续仅做文档与本地版本控制。不得把更新文档理解成新的构建、部署、测试或GPU操作授权。


## 用户自行部署命令（最新构建）

用户最新要求：全部文档/Git完成后由用户自己部署实测，助手不再启停或代发请求。完整入口与参数见[用户自行部署命令](request-observability-user-deploy-direct-20261019.md)。入口只使用build/request-observability-adoption-view-20261019/tools和同目录85b6b417…61b1库；自动开启本次raw监控，遇现有8080或其他服务直接退出，不杀进程。服务自带warmup与用户实测分开；入口只做model-list GET ready，不发推理。入口已静态检查，助手未执行。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。


## 2026-10-20 最终交接状态（用户已结束本代理）

最新完整交接：`docs/request-observability-handoff-20261020.md`；新窗口提示：`docs/request-observability-next-window-prompt-20261020.md`。唯一源码fastllm，修复分支fix/request-phase-heartbeat-20261020；代码03a74c9a，master仍5aeae878，未合并/回退。最新build/inference-only-heartbeat-20261020T024449387374Z，库SHA705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3。77项CPU/新目录SM75/-j36构建和产物检查通过；实际用户启动仍失败，推理期每秒显示未完成真实客户端验收，不能宣称全部运行验收成功。

03a仅纠正误加的部署心跳联动：加载保持原样，推理每秒phase_status保留，user是debug/raw严格子集。首次启动被host OOM杀死已有内核证据；64.236GiB真实control.log的索引重建会ReadWholeFile整读，master同样有此代码；当前是否实际触发重建尚未查核，无分配栈/CPU复现/修复。一次startup原始阶段runtime_buffers明确且RSS暴涨；并行-j36构建的内存竞争未量化，不得用未排除混杂的数据断言单一根因。control.log是权威缓存记录，禁止当普通日志删除。只读快照11:03+08时无服务/8080监听，后续需再核对。

用户最新只授权更新文档/交接；本代理已停止实现与调查，没有再构建、部署或GPU动作。下一AI先只读核对后等用户指定基准/回退或修复方向。所有历史“自动部署/当前PID/旧源码路径/最新构建”只属当时时点，禁止直接执行旧入口。57项历史evidence删除保持未暂存；旧损失和留痕缺口不因新提交抹去。
