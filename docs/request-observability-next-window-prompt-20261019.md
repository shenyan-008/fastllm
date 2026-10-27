> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 本旧提示词不再作为接手指令；请复制20261020的新提示词。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口接续提示词（2026-10-19，真实物理直读已实测）

先只读核对；不要自动构建、启停、切版本、清缓存、代发推理或回退。用户实际推理/性能请求永远只能由用户发起。当前任务是全量文档与本地Git留档，不是继续优化授权。

阅读顺序：本目录[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md) → [物理直读文档](request-observability-physical-direct-20261019.md) → [request-observability-actions-ledger-20261019.md](request-observability-actions-ledger-20261019.md) → [证据清单](request-observability-physical-direct-evidence-20261019.json) → 根EXPERIENCE.md末尾2026-10-19纠正项。旧提示词仅历史参考。

源码/mapped库必须区分：工作树/mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019，分支fix/b21-physical-direct-io-20261019；实际构建运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc；当前HEAD含后续docs-only提交，先git status/log核对，禁止reset/clean/push。生产构建树build/request-observability-adoption-view-20261019；实际安装树build/request-observability-20261016；加载库SHA85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1。启动原文和环境见logs/b21-physical-direct-preparation-20261019T084940803083/deployment-command.json，不能从其他旧脚本猜配置。

已知服务110577、monitor110595、8080、KV818688，FASTLLM_PREFIX_CACHE_DIRECT_IO=1。监控2秒、3600秒自09:06左右起，可能到期，先只读核对PID/starttime/port/mapped inode和监控新鲜度，不擅自附加/重启。所有命令先写logs/actions.jsonl；构建仅在用户授权时后台SM75/-j30；旧运行库先cp验SHA再mv保inode。

唯一当前物理基准：用户a3b171edef4b4060a1661f481a700d33恢复124928token，payload4237409515B，18273.477tokens/s、6836.575ms，status=ok。raw io_mode=direct/1262次/4800638976B；进程和NVMe增量也均4800638976B。20K仍需≤6246.400ms，差590.175ms，门槛不许下调。read3072.102/import3762.212ms；publish1816.024含在import，commit408.525含在publish；H2D840.900、assemble200.133、ReadMany456.951是子段，不重复算。

历史19728.365/22690.640为页缓存主导，排除物理验收；当前O_DIRECT开关和对齐/禁止回落来自d380bf35，110记录+36区间CPU控制通过，不代表全局无性能退化。两项原优化10f167b2/005f059a仍在；缺同条件完整物理A/B、全模型输出/并发/写盘/长期内存验证，不承诺零代价，不新增GPU长跑。

事故纪律：曾把无用户实测的启动CUDA719误作实测失败并提前回退，错误条件判定已纠正；后经用户指令完整还原两项优化，再显式直读部署。GPU0–4曾Xid79、共享root00:02.0链路x0，后恢复x16；只证明当时共享分支失联，根因/永久损坏未知，不能说是优化导致或已修好。失败立即停并报告，不循环启动或擅自复位、换卡、回退。

行动记录本次审计发现79行非标准JSONL，派生精确分段后仍1行未完全分段；保留原字节和逐行/字节索引，不改写或补造。早期source read缺口保留。最新本地提交和checkpoint标签见完成收据/真实git，源码库和证据均未丢。第一步报告只读核对差异及真实物理基准，然后等用户指令。


## 用户自行部署命令（最新构建）

用户最新要求：全部文档/Git完成后由用户自己部署实测，助手不再启停或代发请求。完整入口与参数见[用户自行部署命令](request-observability-user-deploy-direct-20261019.md)。入口只使用build/request-observability-adoption-view-20261019/tools和同目录85b6b417…61b1库；自动开启本次raw监控，遇现有8080或其他服务直接退出，不杀进程。服务自带warmup与用户实测分开；入口只做model-list GET ready，不发推理。入口已静态检查，助手未执行。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。
