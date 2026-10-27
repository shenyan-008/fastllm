> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](docs/master-baseline-handoff-20261020.md) · [新窗口提示](docs/master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 当前接续入口：** [完整交接](docs/request-observability-handoff-20261020.md) · [新窗口提示](docs/request-observability-next-window-prompt-20261020.md)。用户已结束本代理，只做文档交接；不得据旧“自动部署/最新现场”条目执行动作。master未改，运行故障尚未解决。
> **2026-10-22 08:05 最新交接（覆盖本页旧横幅）：** [P0 交接](docs/inference-p0-handoff-20261021.md) §17 · [新窗口提示词](docs/inference-p0-next-window-prompt-20261022.md)。块尾 L1 登记（100K 时 452 ms/块）已移到后台线程（工作区未提交、未部署），16K 实测块尾 ~1 ms；剩余每块 8–10% 空档未归因；100K 两次都在 90.75 s 被服务端取消（未定位）。生产 8080 仍是 quiet-idle（PID 6591 / lib 26bd43c2）；5–9 已停。HEAD 65704d6c+文档提交，master 5aeae878，57 项删除未暂存。

> **2026-10-21 22:40 最新交接（覆盖本页旧横幅）：** [P0 交接](docs/inference-p0-handoff-20261021.md) · [新窗口提示词](docs/inference-p0-next-window-prompt-20261021.md)。仅“中断后仍计算/排队”已修（7fa8550d，5–9 实测）；半路卡死、GPU 100↔0 未修好。已加诊断（每线程CPU%、[ckpt] 打点）与 idle_sample 静音（9dbcf483）。推荐部署包 `build/quiet-idle-20261021T2225Z/production`（lib 2b50db0e）；生产 0–4 于 22:04 由用户自行部署 `inference-p0`（lib 9ec03805，PID 516524）。HEAD 以 git log -1 为准；master 5aeae878 未动，57 项删除未暂存。

> **2026-10-21 最新换AI交接：未修复验收。** [完整当前交接](docs/snapshot-copy-repair-handoff-20261021.md)。代码84af5260、SM75/-j30新包构建/CPU/静态核验通过，未部署未GPU实测；最新2365文本长停顿未定位。当前运行旧包API36371/8080/GPU0–4，接手实时重核；旧master/5–9进程及监控均为历史。第一步只读核对，不据旧批准启停/部署/发请求。

> **2026-10-21 14:27（+08）状态更新：master 已部署并完成一条 4K 单并发图文实测；feature 计时包 69e2576f 已构建，尚未部署或实测，性能未修复验收。** 当前 API 51097/8080，实测监控已结束。后续开发仍在 `feat/inference-per-second-status-20261020`。详见 [预填充定位与新包状态](docs/prefill-gap-diagnosis-20261021.md)；本文下方旧 PID、未部署和监控横幅仅为历史。

> **2026-10-21 最新构建规则：从下一次新启动构建起，全部构建统一默认 30 线程（`make -j30` / `cmake --build ... --parallel 30`），已启动的构建按原配置继续，不因本次规则变更中断；后续新构建覆盖旧 36 线程及“必须吃满 CPU”要求，避免影响其他项目和服务。显式 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）和固定目录规范保持。本文旧阶段中的 `-j36` 及历史计划仅保留当时记录，不再作为后续执行依据；历史收据不改写。**

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](docs/inference-stall-handoff-20261021.md) · [完整新窗口提示词](docs/inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-21 当前：账本修复版已实际部署，待用户复现验收。** 源码3ae254c1，[修复与证据](docs/cache-ledger-stall-repair-20261021.md)。8080/API139495、中文user139496，库SHA d1a88100…40fb489a；新build/debug-evidence-stall-ledger-repair-20261021-r1/production。原71839卡死现场已存，单次正常SIGINT退出，保留SSD/20261020。新日志logs/user-deploy-stallledger-20261021T010819740837480Z，完整debug/raw/user/diagnostics；监控140878每5秒，至09:39左右只停监控。CPU已复现/修复账本超限重复全表扫，5target所有权/发布/回归通过；当前未代发模型请求，不把startup ready报成旧卡死已实机闭环。master仍5aeae878、57历史删除未暂存。下文均为历史阶段。

> **2026-10-21 当前生产故障，修复CPU验收已通过：** 生产71839仍卡在原生CPU线程，未替换。缓存账本超限全表扫描已actual-header T0复现并完成5target回归；[修复证据](docs/cache-ledger-stall-repair-20261021.md)。下一步新目录SM75/-j36构建，不把CPU通过当线上恢复。监控126018已运行，当前热PC采样仍待用户；master5aeae878不动、57历史删除不暂存。下文旧“等待复现/已部署”状态保留历史。

> **2026-10-21 当前已部署并等待用户复现：** [停滞诊断修复与验收](docs/debug-evidence-stall-20261021.md)。完整运行包build/debug-evidence-stall-20261021-r2，native9bb1d7dc/Python61b70c2d，库SHA4b8d8aa7…bccf7a0；生产API71839/中文user71840，8080 ready、GPU0–4。保留SSD/20261020；debug/raw/user与独立diagnostics在logs/user-deploy-stalldiag-20261021T001624289280363Z。监控74364每5秒/30分钟（08:48左右只停监控，不停服务），生产模型请求由用户发起，本轮代发0。原T1失败保留，native有限收尾与user复活已分开，真实raw定向关闭；历史几十分钟GPU零负载根因待复现。master仍5aeae878，57历史删除未暂存。下文为历史阶段。

> **2026-10-20 用户授权已实际部署：** [新版本部署与监控](docs/debug-evidence-deployment-20261020.md)。23:48:55 ready，8080/server284807/colorizer284806，实际新production库d28cc597…94e7d、native5a4b2d04/Pythonb8e46241已核对。中文user与完整debug日志新目录user-deploy-debugrepair-20261020T154610621587450Z-284801；独立5秒/2小时监控。只启动一次，未停止旧服务（启动前已无服务），未发推理请求，断连实机验收待用户；master未改。下方历史“未部署”状态已过时。

> **2026-10-20 最新交付：** [断连事实源与终态修复](docs/debug-evidence-repair-20261020.md)。新build/debug-evidence-repair-20261020-r1/production已成功，SM75/-j36，库SHA d28cc597…94e7d；native5a4b2d04/Pythonb8e46241。联合失败已定向关闭、独立复核29项及新库依赖2项全过，en/zh/raw无损。中文/英文部署脚本在logs/debug-evidence-repair-20261020-r1/deployment，未执行，由用户切换实测。当前旧服务未动、master仍5aeae878，57项历史删除未暂存；真实GPU/客户端超时/插件源码归责未验收。下面均为历史阶段。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](docs/user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

> **2026-10-20 首批修复已交付（未部署）：** [实现、验收与构建收据](docs/inference-status-capacity-repair-20261020.md)。主实现 742a2fda，修正 777f0cb9；CPU/T0 范围通过（首轮夹具失败与定向复核均保留），新 build/inference-status-repair-20261020-r1 构建/165 文件/SM75/依赖/ABI 通过。库 SHA256 4d7a66bb…3dd75102。8080 最近无监听，本轮无启停/推理；真实 GPU/性能待用户实测。下面横幅为历史阶段。

> **2026-10-20 当前修复进行中：** [推理状态与容量修复](docs/inference-status-capacity-repair-20261020.md)。首批完整实现 742a2fda；联合 CPU/T0 范围已有通过证据；首次生产构建 private store 访问失败，经 777f0cb9 公开 getter 修正和定向 T0 后续编译中，尚未部署。新 build/inference-status-repair-20261020-r1，证据 logs/inference-status-repair-20261020-r1。下文现场为历史。

> **2026-10-20 14:05 +08 当前唯一接续入口：** [完整交接](docs/inference-per-second-handoff-20261020.md) · [新窗口提示词](docs/inference-per-second-next-window-prompt-20261020.md)。分支 `feat/inference-per-second-status-20261020`（HEAD `765bbe40`，最后一次代码提交 `5d002511`，基于 master `5aeae878`）。每秒状态显示、时间戳/CPU·内存·GPU、`--user-log`、v4 有界重建、元数据上限对齐均已完成并有证据；旧 `SSD/20261019` 经用户同意舍弃、未删除。**未闭环**：多次请求后缓存突然失效（未定位，需 T1 复现）；缓存剩余容量显示（SSD/L1 支撑现成，L2 待定开关或 getter）；117K/256K 长上下文未验收。下文旧横幅保留历史。

> **2026-10-20 13:55 +08 当前开发线：** 分支 `feat/inference-per-second-status-20261020`（HEAD `402fd3fa`，基于 master `5aeae878`）。已完成：推理每秒状态显示（native/python 分源、空转也打印、时间戳、CPU/内存/GPU、`--user-log`，提交 `22a95e4a/87e71268/51099ee3`）；v4 重建改有界流式（`8c0777a8`，2.1GiB 日志峰值 RSS 4470→377MB）；元数据上限写入/读取对齐（`402fd3fa`）。**旧缓存已关闭**：用户明确旧 `SSD/20261019` 可舍弃、不再阻塞，服务侧 `v4_record_length` 差异不再追（诊断已留在代码里）；旧目录仍在磁盘上未删除。详见 [docs/inference-per-second-20261020.md](docs/inference-per-second-20261020.md)。

# 项目技能

## Skills

### Available skills

- git-commit-zh-split: 当用户要求提交代码、整理提交、准备 commit、拆分 commit、push，或指定提交与推送规范时使用。默认使用中文提交信息，将差异较大的改动拆分为多个提交；推送前先执行 fetch、stash、rebase、stash pop，再 push。 (file: /mnt/nvme/LLM/0925/fastllm/.codex/skills/git-commit-zh-split/SKILL.md)
- fastllm-triton-ops: 当需要在 FastLLM CUDA 后端添加、扩展、调试、验证或测速 Triton 生成的算子时使用，覆盖 Python 编译服务、cubin 缓存、C++ fallback 接入和验证流程。 (file: /root/github/newgit2/fastllm/.codex/skills/fastllm-triton-ops/SKILL.md)

### How to use skills

- Discovery: 上面列出的 skill 是当前仓库可用的项目级 skill。
- Trigger rules: 当用户直接提到 skill 名称，或请求明显匹配 skill 描述时，必须使用对应 skill。
- Missing/blocked: 如果 skill 文件缺失或无法读取，简短说明后继续采用最佳替代方案。
- Context hygiene: 先读 `SKILL.md`，只在需要时再加载更多上下文。

## 构建 / 编译（强制，用户 2026-10-21 更新）

- 从下一次新启动构建起，全部构建/编译统一默认使用 **30 线程**（`-j30`）；覆盖旧 36 线程和“必须把 CPU 完全利用满”的要求，为其他项目和服务保留资源。已经启动的构建按原配置继续，不因本次规则变更中断。
- **只需要 SM75**：必须显式设置 `-DCMAKE_CUDA_ARCHITECTURES=75`。
  （实测：不设置时 CMake 会为全部架构生成 CUDA 代码，编译极慢；设置后 `CMakeCache.txt` 应为 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`。）
- 标准命令：
  ```bash
  cd <build-dir>   # 必须为 /mnt/nvme/LLM/0925/build 下新建的命名子目录
  cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm   # 其余选项参照已核验配置
  make -j30 fastllm_tools
  ```
- 校验：日志 `[100%] Built target fastllm_tools`、`grep -ci 'error:' <log>` = 0；保存编译并发与系统负载快照，核对使用 `-j30`。不要为了吃满 CPU 提高并发或叠加构建；编译器子进程数不等于 make 的 job 数。
- 同一 build 目录同一时刻只允许一个构建；起构建前先查是否已有 make 在跑。

## 跑前判定（强制，用户 2026-10-03 指定）

- **任何实机跑之前，必须先判定"本次要验证的东西能否提前复现"**；判定结论与依据必须写在当轮汇报里。
- **能提前复现的，必须用提前复现**：T0 = store 级探针（无 GPU、秒级，见 `evidence/tools/`）；T1 = 压缩配置短跑（`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB` 压小 ⇒ 死点 token = 设定 MiB × 512，配合 `FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL` 与 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB`，1~2 分钟）。
- **禁止**为了调试/定位/回归去跑 147456 / 256000 这类长跑（浪费机时与电）。
- 长跑（真实配置完整跑）**只允许用于最终验收，且只允许一次**；若验收失败，先回 T0/T1 复现定位，不许直接再跑一次长跑。
- 详细配方与来历见 `/mnt/nvme/LLM/0925/EXPERIENCE.md`（`死点可前移公式` / `死点压缩配方` / `分层测试策略`）。
## 固定目录规范（强制，用户 2026-10-13 指定）

- **构建目录固定为** `/mnt/nvme/LLM/0925/build`。所有 CMake build tree、编译产物和构建临时文件都必须位于该目录下；不得在 `fastllm` 源码目录或其他路径创建、复用构建目录。
- **日志目录固定为** `/mnt/nvme/LLM/0925/logs`。构建日志、服务日志、测试日志、监控输出、命令记录和验收报告等运行产物统一写入该目录或其子目录；不得把新日志写入源码树、`build` 或其他临时位置。
- **实机测试数据固定使用** `/mnt/nvme/LLM/0925/测试` 下的数据。实机测试的 prompt、样本、请求输入和基准数据必须从该目录读取；不得临时改用其他目录中的同类数据替代。
- **启用 SSD 缓存时，缓存根目录固定为** `/mnt/nvme/LLM/0925/SSD`。`--prefix_cache_dir` 以及其他 SSD/磁盘缓存路径必须指向该目录或其专用子目录（例如 `/mnt/nvme/LLM/0925/SSD/<run-name>`）；不得使用 `runtime`、`/tmp`、源码树、`build` 或项目外路径存放启用中的 SSD 缓存。
- 新建运行目录时应保留四个根目录的用途边界：构建只进 `build`，日志只进 `logs`，实机输入只从 `测试` 取，SSD 缓存只进 `SSD`。已有历史证据不迁移、不覆盖；后续命令和脚本按本规范执行。

## 行动留痕规范（强制，用户 2026-10-13 指定）

- **每一次行动都必须实时落盘留痕**：执行命令、读取或修改文件、构建、启动或停止服务、测试、监控、清理和失败退出，都必须在行动发生时写入 `/mnt/nvme/LLM/0925/logs` 下对应的日志或 `actions.jsonl`；禁止事后补记、补造、回填或凭记忆重建记录。
- **先记录、后执行**：涉及实机测试、构建、服务启动、缓存读写或任何会改变现场的操作，必须先落盘记录完整命令、工作目录、时间、分支/提交、构建目录、日志路径、GPU 映射、环境变量和预期结果，再执行；执行结束后立即追加真实退出码、停止原因、结果和资源收尾状态。
- **测试数据必须单独记录来源**：每次测试都要实时记录实际读取的 `/mnt/nvme/LLM/0925/测试` 文件路径、文件大小、修改时间、SHA256、编码或解析方式、请求/样本范围及生成的输入清单。禁止先运行测试再补记数据来源，禁止用未记录或其他目录的数据替代。
- **证据只认原始记录**：日志、命令记录、输入哈希、stdout/stderr、退出码和资源快照必须保留原始内容；失败、取消、中断、超时和未完成动作也必须即时记录，不得删除、覆盖或改写以后的历史记录。
- **记录失败即停止相关动作**：如果动作前的留痕写入失败、日志路径不可用、测试数据哈希无法取得或记录与实际命令不一致，必须拒绝执行该动作，先修复记录链路；不得执行后再补救。
## 请求观测任务：唯一权威入口（2026-10-17）

唯一方案与当前证据：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。当前接续看27节，未闭环计数25节，最近实现/构建26节；旧章节保留历史时态。

- 当前优先B21性能P0：用户117760-token实测4269.352 tokens/s仍不够，按27节先CPU/T0自审读取和L1发布瓶颈，不因相对旧版改善关闭或自行降低阈值。
- 产品/测试5e4b53c6已构建并有真实用户证据；B01/B02已修核心范围保持，其他完整矩阵与旧严格性能未闭环，当前总数16。
- user来自完整debug/raw，颜色不动，native/Python callback/请求均速分源；下面严格投影规则保持。
- 最新库、实际PID/映射、监控到期和原完整直接user命令见27节。接手再次只读核对，不自动启停；后台采样不等于AI实时分析。
- SSE测速与reasoning/answer分账取消；旧+0.734%门禁不重试、不放宽。禁止修改受保护master/旧build、push/reset/clean、覆盖历史日志/SSD或长跑定位。

当前源码与构建目录分离，构建时必须显式指定当前源码路径，沿用既有 Cache：

```bash
cd /mnt/nvme/LLM/0925/build/<new-build-name>
cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm
make -j30 fastllm_tools
```

任何动作先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl`，源码自审查完成后才构建，失败或预见性失败立即报告并停止，不重试同一失败路径；阶段结束保存中文本地 Git checkpoint。

## 请求观测 debug/raw-first 与 user 子集维护规则（2026-10-17）

请求观测必须先维护唯一的 debug/raw 原始事实源，再维护 user 显示子集。`user` 永远是 `debug/raw` 的严格投影，不是第二套采集或统计实现。

- 任何新增事件、字段、计数、计时、缓存层状态、Vision 状态、prefill、native decode、SSD 速度或错误信息，必须先在 native/Python debug/raw 中产生并验证；只有该字段已经出现在 debug/raw、来源和口径明确后，才允许把它加入 user 白名单。
- 禁止在 user 侧新增独立事件、独立计数器、独立计时器、缓存查询、重新 tokenize、合计、推算、补零、猜测或 fallback。user 只能筛选已有事件和字段、改写标签并格式化终端副本；数值必须逐项复制对应 debug/raw 事件，事件先后顺序和既有颜色规则必须保留。
- **禁止 user 独立修复/添加底层事件、数据或统计口径。新增必须先加 debug/raw，再加 user；修复必须先核对原生底层与 debug/raw，数据或计量错误先在该事实源修正和验证，禁止在 user 里另写修正逻辑。**
- 如果用户要求的数值在 debug/raw 中不存在或不可靠，先停止 user 显示改动，先补 debug/raw 的真实产生和验证；数据不可用时 user 省略或显示 `unknown`，不得伪造。
- debug/raw 必须无损保留完整事件、字段、来源、时间、公开 request id 和 native handle；user 可以隐藏调试字段，但不得删除、重排或改写 raw/debug 事实。相同事件的 user 去重只能发生在终端投影，不能改变 raw/debug。
- user 的可读性改动必须同时补充“debug/raw 事件存在性、来源、原值、顺序、缺失值和颜色不变”测试；先通过 host/T0，再进行实机验证。禁止只测试 user 文本而不验证对应 debug/raw 原始事件。
- 加载阶段在 off/user/debug 中都原样透传；ready 后 user 才启用投影。颜色只改变终端副本，server.log/raw 必须保持无 ANSI。
- 维护顺序固定为：debug/raw 事件与字段实现 → debug/raw host/T0 验证 → user 严格子集投影 → user host/T0 验证 → 新库构建与实机验证。任何 user 新增显示都必须能在 debug/raw 中找到同源证据。
- 完整合同：`/mnt/nvme/LLM/0925/fastllm/docs/request-observability-contract-20261016.md`；本规则不能被 user 临时显示需求绕过。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
