> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](docs/master-baseline-handoff-20261020.md) · [新窗口提示](docs/master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 当前接续入口：** [完整交接](docs/request-observability-handoff-20261020.md) · [新窗口提示](docs/request-observability-next-window-prompt-20261020.md)。用户已结束本代理，只做文档交接；不得据旧“自动部署/最新现场”条目执行动作。master未改，运行故障尚未解决。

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
