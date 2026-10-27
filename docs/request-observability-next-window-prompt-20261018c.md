> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 本旧提示词不再作为接手指令；请复制20261020的新提示词。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口接续提示词（2026-10-18 18:15 +08）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

> 当前部署：5fb9a761/ac560cb1，服务245447，监控246359；等待用户实际请求。后续构建成功直接部署监控，授权见LIMITS.md。

> 当前接续以契约第31节和[局部优化阶段证据](request-observability-local-opt-20261018.md)为准：代码5fb9a761，候选已构建、未部署，20K未验证；下文旧现场仅作对应时点历史。

你是接续 FastLLM 请求观测 + B21 SSD→L1 性能工作的新 AI。请先只读核对现场，不要自动启停或部署任何东西。

## 一、当前现场（必须自己核对）

- 工作目录：/mnt/nvme/LLM/0925
- 源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
  分支 fix/pstate-accesslog-silent-20261015，HEAD 06b99927（docs-only；代码层 989be2bc = Revert 重叠实验），工作区应干净。
- 构建目录：/mnt/nvme/LLM/0925/build/request-observability-20261016
  部署库 sha256 应为 ee86cd0c2f412052f1bf13438bf2be0fa3e605960d7d91b24c4cbc7e55351420。
- 服务：8080 LISTEN，pid 77808；监控 pid 81757（run /mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261018T1810Z）。
- KV 池 818688 token。
- 若上述任何一项不符，先报告差异，不要继续改。

核对命令：
    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 status --short
    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 log -5 --oneline
    sha256sum /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so
    pgrep -f 'ftllm.cli server'; ss -ltnp | grep :8080
    grep -F libfastllm_tools.so /proc/<pid>/maps

## 二、必读

0. docs/request-observability-b21-evidence-20261018.md（证据总包：现场、实测序列、逐段原始事件、实验台账、掉卡事故、硬件数据、未证实项）

1. docs/request-observability-contract-20261016.md 的 29 节（当前事实）、28 节（上一窗口回退）、27.7（10K 达成）
2. AGENT_HANDOFF.md 末尾 2026-10-18 18:15 一节
3. TASK_STATUS.md
4. /mnt/nvme/LLM/0925/EXPERIENCE.md 末尾 2026-10-18 的全部条目（上午 8 条 + 傍晚 9 条：计时口径、计数器口径、线程翻倍、scratch 掉卡、硬件事实、commit 2.2%、零初始化、交接纪律、当前现场）
5. docs/request-observability-next-window-prompt-20261018b.md（上一版提示词，仅历史参考）

## 三、目标

用户要求 B21 SSD→L1 恢复达到 20000 tokens/s，门槛不许下调。当前 11067.559 tokens/s（102400 token，总恢复 9252.266 ms）。20K 需要同规模总恢复约 5.0 s。

## 四、已测到的构成（102400 token，payload 3,495,151,955 B）

| 段 | ms | 说明 |
| --- | ---: | --- |
| read | 3632.959 | 917.499 MiB/s |
| 盘（线程累加） | 7608.8 | ÷16 ≈ 2.3 s 墙钟 |
| 对象 SHA-256（线程累加） | 11604.8 | ÷16 ≈ 1.2 s 墙钟 |
| assemble | 1876.6 | 32 KB/次 × 409408 次（推断约 12.8 GB，未证实） |
| h2d | 800.3 | 接近 PCIe 上限 |
| publish | 2110.0 | commit 710.9（prepare 526.4、alloc 151.0）、callback 484.9、adopt 402.6、lease 233.1、identities 200.3 |
| 总恢复 | 9252.266 | 11067.559 tokens/s |

关键结论：read 是盘 2.3 s 与哈希 1.2 s 串行；主线程 400 块只花 28 ms，join 等预取 1632.7 ms。

## 五、本窗口试过并失败的（不要重复）

1. scratch 缓冲复用：assemble 1756→1830 ms，无收益；该库 c7699331 在 14:48 触发 unspecified launch failure，GPU0–4 掉驱动（后恢复）。不要再部署 scratch 版本。
2. A/B 重叠（读记录 vs 对象哈希）：read 3633→5118 ms，disk 7.6→15.2 s、extract 11.6→21.1 s，线程翻倍互抢；已 git revert（989be2bc）。
3. CanonicalKey 并行预计算：T0 2.56M 身份 14103.9→13799.1 ms，只有 2.2%；未部署，改动已撤回。
4. 同构整块拷贝 / identity 判定放宽：无变化。
5. 零初始化移除：kv 2733.9→2446.9 ms，有效，保留。

## 六、硬件事实

- CPU Intel Xeon E5-2696 v3：18C36T，AVX2，无 SHA-NI、无 AVX-512。
- DiskPrefixCache::Digest：337 MB/s（1T）、2.86 GB/s（16T）、4.62 GB/s（32T）。
- OpenSSL SHA-256 468 MB/s；SHA-512 666 MB/s（1.42×，但改身份长度与格式）。
- SSD DAPUSTOR DPH311T4T003T8：O_DIRECT 顺序读 2.9 GB/s；恢复时设备吞吐 1.61 GB/s。

## 七、下一步候选（按证据强度，一次只做一个）

1. 读并行度：有界流水，总线程数不变（如 8 读 + 8 算 + 有界队列），先 T0 验证线程数不翻倍；或提高 pread 深度。
2. 发布：按身份分片并行提交；离线探针 test/api/ssd_ledger_commit_t0.cpp（20000 页 × 128 manager 约 2.56M 身份，commit 约 14 s）。
3. assemble：先加真实 memcpy 字节计数，证实 12.8 GB 推断后再决定是否合并/跳过复制。
4. H2D 0.80 s 接近上限，不建议再压。

## 八、硬性纪律（用户明确要求）

- 不要自动启停/部署；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令，一次指令只做一次。
- 每个动作先写 /mnt/nvme/LLM/0925/logs/actions.jsonl（命令、目录、提交、库 sha、日志路径、预期）。
- 构建只用后台 job；必须 -j30、-DCMAKE_CUDA_ARCHITECTURES=75。
- 重建前先把运行中的 libfastllm_tools.so cp 到 logs 目录保 inode，再 mv 走，禁止就地覆盖。
- 一次只改一个变量；先 T0/离线探针验证，再构建；没实测不报数字。
- 失败立即停、立即报告；回退只在用户明确说回退时做。
- 不要 push/reset/clean，不要丢弃工作区改动。

## 九、关键路径

- 启动脚本：logs/user-deploy-monitor-20261017T2035Z/launch-20261017T2035Z.sh
- 监控：build/request-observability-20261016/host-probes/user_deploy_monitor_20261017T102123.py --pid <pid> --run <dir> --duration 3600
- 原始日志：logs/debug-user-deploy-20261016-r8.raw.log（事件 cache_read_profile / cache_load_phase / cache_h2d_profile / cache_publish_profile / cache_restore_profile）
- T0 探针：build/request-observability-20261016/host-probes/read-amp-20261017T1145Z/ssd_read_amp_t0
- 摘要速率探针：build/host-probes/digest-rate-20261018/digest_rate
- 账本探针：build/host-probes/ledger-t0-20261018/probe2

## 十、第一步

只读核对第一、二节；向用户报告现场是否一致、当前 11067.559 tokens/s 与 9252.266 ms 的构成，然后等用户指定下一项。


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
