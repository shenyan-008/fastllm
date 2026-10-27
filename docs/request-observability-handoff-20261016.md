> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 请求观测交接（2026-10-18 11:00）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

> 当前部署：5fb9a761/ac560cb1，服务245447，监控246359；等待用户实际请求。后续构建成功直接部署监控，授权见LIMITS.md。

> 当前接续以契约第31节和[局部优化阶段证据](request-observability-local-opt-20261018.md)为准：代码5fb9a761，候选已构建、未部署，20K未验证；下文旧现场仅作对应时点历史。

唯一权威方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)，**当前接续看 28 节**（本窗口回退与真实命中），计数 25 节，历史批次 26 节，10K 演进 27.7 节。

当前状态：源码 `4c2ce5fa`（HEAD `1967522f` docs-only），无代码改动，本窗口交接文档有未提交更新；库 `ac98f7b3…c73d4`；服务 8080 pid 88386；监控 pid 91713（约 11:15 到期）。

B21：**10K 已达成**（最近真实 L3 命中 90112 token：10565.992 tokens/s、总恢复 8528.494 ms、read 3767.888 ms / 782.171 MiB/s）。**20K 未达成**，需总恢复 ≤6.40 s；预算 读取 5.37→2.5 / pre_publication 3.84→2.0 / 发布 2.91→1.5。

候选库 `bfc5a01b` 已按用户指令回退；5 个文件改动在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`。回退原因与 MISS 取证见 28.3：lookup 只看 token/media 前缀；v9 检查点 128000+ 比首条请求 91808 长；91776 是另一段；候选库写出的 90112 被旧库命中，说明写路径兼容。

**不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令。新窗口入口：[request-observability-next-window-prompt-20261018b.md](request-observability-next-window-prompt-20261018b.md)。经验教训：`/mnt/nvme/LLM/0925/EXPERIENCE.md` 末尾 2026-10-18 的 8 条。


## 2026-10-18 18:15 更新（本窗口交接）

- HEAD **989be2bc**（Revert 重叠实验），工作区干净；部署库 **ee86cd0c…1420**；服务 pid **77808**；监控 **81757**（run logs/user-deploy-monitor-20261018T1810Z）。
- 最近真实命中（102400 token）：read **3632.959 ms**（917.499 MiB/s）、import 5617.331、总恢复 **9252.266 ms**、**11067.559 tokens/s**。
- 分解：read = 盘 2.3 s + 哈希 1.2 s 串行（thread 累加 7.6 s / 11.6 s）；load_phase join 1632.7、loop 1662.1；h2d assemble 1876.6 + h2d 800.3；publish 2110.0（commit 710.9/prepare 526.4）。
- 本轮否决并回退：A/B 重叠（read→5118 ms，线程翻倍互抢）；scratch 复用（无收益，且 c7699331 于 14:48 触发 GPU0–4 掉驱动）；CanonicalKey 预计算（T0 仅 2.2%，未部署）。
- 保留：零初始化移除（kv -287 ms）、H2D/span/read/load_phase 计数。
- 硬件：E5-2696 v3 无 SHA-NI（36T，AVX2）；Digest 337 MB/s（1T）/2.86 GB/s（16T）/4.62 GB/s（32T）；SSD 2.9 GB/s（O_DIRECT）。
- 新窗口入口：docs/request-observability-next-window-prompt-20261018c.md；契约接续 29 节。
- 纪律：不自动启停/部署；任何 restart/deploy 需用户逐字指令；动作先写 logs/actions.jsonl；-j30+SM75；先 T0 后部署；没实测不报数字。

证据总包：docs/request-observability-b21-evidence-20261018.md。

新窗口提示词纯文本副本：logs/b21-handoff-20261018T1830Z/NEXT-WINDOW-PROMPT-20261018c.txt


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

详见[局部优化阶段证据与重写经验](request-observability-local-opt-20261018.md)。原始证据logs/b21-local-opt-20261018T124307Z/，包括JOINT-T0-RESULT.json、DELIVERY.json、REWRITE-LESSONS.json及所有原始stdout/stderr。


## 2026-10-18 本轮部署就绪与持续授权

2026-10-18 最新部署更新：代码5fb9a761已部署，库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e；服务245447，监控246359，8080 ready、/v1/models HTTP200、KV池818688；日志logs/b21-local-deploy-20261018T131442Z/，ready-loaded-service.json为原始收据。等待用户实际请求，未代发推理；端到端20K尚未验证。

用户最新持续授权已追加LIMITS.md：每轮优化验收/构建成功后直接部署一次、开监控并通知实测，不再重复询问；失败报告、不循环重启或擅自回退。该最新指令覆盖旧“每轮再次询问”的限制解释。下文“候选未部署”为部署前时点历史，不代表当前现场。
