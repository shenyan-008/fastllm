> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# B21 操作、事故与证据留痕台账（2026-10-19）

此文整理已经发生的动作和证据，不冒充当时的原始事前记录；每次动作原始条目仍在logs/actions.jsonl。本次文档更新授权不涉及服务、GPU、缓存、构建或实测。最新结果与状态见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)。

| 阶段 | 实际动作/结果 | 证据与处置 |
| --- | --- | --- |
| 07:34候选启动 | 005f059a连同10f167b2构建库894a3182，native53001唯一启动，warmup CUDA719后退出；无用户请求 | logs/b21-read-mincopy-deploy-20261018T233446Z/raw.log；启动故障不能判性能退化 |
| 07:37错误回退 | 无耗时/tokens/s对照却切到f948e5b7、恢复99bd5a4b，条件未成立 | 同run ROLLBACK-RESULT/rollback-operations；提前回退属错误。旧命令保护误匹配自身在回退写入前中止，实际用switch，未reset/clean；候选未删除 |
| 07:59明确授权基线部署 | b7076196/native25304在warmup再次CUDA719，未ready/用户请求 | logs/b21-fastest-user-redeploy-20261018T235503Z/；没有再回退/重试。内核Xid79、root00:02.0 x0已只读取证，诱因未证明 |
| 08:27基线重启成功 | b7076196/native36718，用户恢复122880token，17549.981tokens/s | logs/b21-fastest-final-authorized-20261019T002459Z/；物理NVMe4750606336B，buffered路径，不等于严格O_DIRECT |
| 08:41按用户还原候选 | ddbeb644/894a3182，native67913，22690.640tokens/s | logs/b21-candidate-user-restore-20261019T003846Z/；物理仅917504B，不能计物理SSD目标。没有落实用户直读前提即通知实测，是验收口径错误 |
| 08:49–09:05显式直读实现 | d380bf35 opt-in O_DIRECT，4096对齐，不支持/IO错不回落；单批CPU110记录+36区间通过；SM75/-j36生产构建通过 | logs/b21-physical-direct-preparation-20261019T084940803083/CPU-RESULT、BUILD-RESULT；定位Open返回类型的脚本一次在源文件写入前失败并报告 |
| 09:06–09:09用户授权重启 | 旧67913空闲后SIGTERM一次，新110577唯一启动，monitor110595；环境/声明/加载库/ready/KV核验 | 同run deployment-command、ready-loaded-service；代理推理请求0 |
| 09:11用户真实直读 | 124928token，18273.477tokens/s、6836.575ms；三方物理4800638976B，status=ok | 同run user-request-1-result/events；20K差590.175ms。仅确认测量有效，未证全局无退化 |
| 本地留档 | 源码/CPU测试/部署文档已在10f167b2/005f059a/d380bf35/ebaeed31；本批追加实测与全量文档、证据清单和checkpoint | 本批git提交与标签在完成收据；没有push/rebase/reset/clean、没有重建/启停 |

## 行动日志完整性与已知缺口

动作日志确实保留，但不能声称“每项从来没有遗漏”：read-mincopy原文记录过一次source读取未经过action包装；保留此事实，不事后补造。事故后“GPU未授权/已授权/warmup等于实测”的解释曾前后矛盾，按实际用户指令和原始动作时序判定；部署自带warmup与用户推理分开，warmup故障不能触发实测失败回退。Codex原生记忆是否启用不能用项目EXPERIENCE.md证明，先前混答已纠正。

本次冻结actions.jsonl的87562090B原始前缀，SHA256=1a2f5dbd8907db01e6a28beaa1a8dc2d09ec03b9d8ff376dda2c07b3351569a4；标准JSON记录11919，79个非标准行精确分出575段，派生索引合计12494项，仍1行未完全分段。派生文件含原行号/字节范围/原行SHA；其目的只是读取历史，不是修复原文或补做事前记录。原始actions继续标准JSON追加，未覆盖、截断或重写。

审计目录：/mnt/nvme/LLM/0925/logs/b21-direct-git-delivery-20261019T091428891068/。

- actions.original-prefix.jsonl：精确原字节快照。
- actions.derived-index.jsonl、actions.format-issues.json、ACTION-RETENTION-RESULT.json：派生索引、79行明细和1行未知范围。
- evidence-snapshot/与docs/request-observability-physical-direct-evidence-20261019.json：本轮84项初始证据及后续追加清单；持续追加日志以具体冻结时间/字节前缀/SHA为准。
- document-before-sync/：两份工作树相关文档改前逐字节备份，原历史段落只增加说明/链接，不篡改证据。

用户要求全部留痕：本次同步包含当前/旧权威文档入口、交接/状态、各候选实验文档、旧提示词历史标识、新接续提示、经验/授权边界、原始证据路径/SHA与本地回退检查点。模型权重、SSD数据、服务配置/进程不在本批文档修改范围。


## 用户自行部署命令（最新构建）

用户最新要求：全部文档/Git完成后由用户自己部署实测，助手不再启停或代发请求。完整入口与参数见[用户自行部署命令](request-observability-user-deploy-direct-20261019.md)。入口只使用build/request-observability-adoption-view-20261019/tools和同目录85b6b417…61b1库；自动开启本次raw监控，遇现有8080或其他服务直接退出，不杀进程。服务自带warmup与用户实测分开；入口只做model-list GET ready，不发推理。入口已静态检查，助手未执行。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。


## 2026-10-20 本窗口交接留痕追加

代码0c97b019为请求phase_status；误扩展启动1123e040、用户纠正后03a74c9a关闭默认联动。03a批次77项CPU/全新构建通过，用户实际启动仍失败；本窗口没有GPU推理请求，未修改master，未回退/清缓存。不可把离线通过称为部署完成。误扩展范围、反复给未解决OOM的新命令、未及时检查64GiB控制日志、并发构建内存竞争的影响未量化等已在根EXPERIENCE与最新交接逐条记录。

原始证据在logs/phase-progress-fix-20261020T013307419007Z、warmup-stall-inspect-20261020T021354051262Z、inference-only-heartbeat-20261020T024449387374Z、oom-live-20261020T025850785042Z、handoff-inference-20261020T030326904299Z。actions.jsonl保留原字节继续追加，历史格式/事前留痕缺口没有被补造为已完整。本次只追加文档，不恢复/删除57项历史跟踪缺失，也未修复现有SSD。
