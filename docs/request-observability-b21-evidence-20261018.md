> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# B21 SSD→L1 证据总包（2026-10-18 18:30）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

> 当前部署：5fb9a761/ac560cb1，服务245447，监控246359；等待用户实际请求。后续构建成功直接部署监控，授权见LIMITS.md。

> 当前接续以契约第31节和[局部优化阶段证据](request-observability-local-opt-20261018.md)为准：代码5fb9a761，候选已构建、未部署，20K未验证；下文旧现场仅作对应时点历史。

本文把接续所需的**全部现场、原始数字、来源路径、复现命令**集中在一处；新窗口不需要再向任何人要数据。

## 0. 当前现场（必须逐项核对）

| 项 | 值 |
| --- | --- |
| 仓库 | /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 |
| 分支 | fix/pstate-accesslog-silent-20261015 |
| HEAD | 989be2bc（Revert 重叠实验），工作区干净 |
| 部署库 | ee86cd0c2f412052f1bf13438bf2be0fa3e605960d7d91b24c4cbc7e55351420 |
| 服务 | pid 77808，0.0.0.0:8080 |
| 监控 | pid 81757，run logs/user-deploy-monitor-20261018T1810Z，2 s 采样 |
| KV 池 | 818688 token（6396 页，pageLen 128） |
| GPU | 0–4 已加载；5–9 空闲 |
| 模型 | /mnt/nvme/Qwen/Qwen3.8-27B-FP8，TP 0,1,2,3（+ DFlash draft 在 GPU4） |
| SSD | /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016，128 GiB |

核对命令：

    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 log -1 --oneline
    git -C /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015 status --short
    sha256sum /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so
    pgrep -af 'ftllm.cli server'; ss -ltnp | grep :8080
    grep -F libfastllm_tools.so /proc/77808/maps

## 1. 启动配置（原文）

脚本：logs/user-deploy-monitor-20261017T2035Z/launch-20261017T2035Z.sh

关键项：
- CUDA_VISIBLE_DEVICES=0,1,2,3,4，CUDA_DEVICE_ORDER=PCI_BUS_ID
- FASTLLM_OBSERVABILITY_MODE=user
- FASTLLM_ACTIVATE_NUMA=ON，FASTLLM_NUMA_THREADS=27
- FASTLLM_PSTATE_ENABLE=1（GPUS 0-4，idle 5 s，util<5%）
- python -B -m ftllm.cli server /mnt/nvme/Qwen/Qwen3.8-27B-FP8 --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3 --prefix_cache true --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016 --prefix_cache_disk_gb 128 --prefix_cache_restore_policy always --prefix_cache_l2 on --prefix_cache_l2_gb 4 --prefix_cache_storage_version 4 --prefix_cache_checkpoint_interval 256 --prefix_cache_checkpoint_jobs 8 --chunked_prefill_size 2048 --speculative_algorithm dflash --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 --speculative_num_draft_tokens 8 --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem --host 0.0.0.0 --port 8080
- 输出经 terminal_colorizer.py：--mode user --log logs/debug-user-deploy-20261016-r8.server.log --raw-log logs/debug-user-deploy-20261016-r8.raw.log

## 2. 今日 L3 实测序列（raw 直接提取，全部同前缀场景）

| UTC | tokens | restore_ms | tokens/s | 当时库 |
| --- | ---: | ---: | ---: | --- |
| 02:30:38 | 90112 | 4758.969 | 10565.992 | ac98f7b3 |
| 03:24:18 | 92160 | 4607.821 | 11477.187 | 422eddcd |
| 04:06:51 | 94208 | 4762.853 | 11491.132 | a9a3abf0 |
| 05:24:25 | 96256 | 4899.110 | 11370.442 | a617a487 |
| 05:36:41 | 98304 | 5283.754 | 11224.858 | bd187fee |
| 05:46:24 | 98304 | 4744.487 | 11971.114 | b8699424 |
| 05:58:04 | 98304 | 4903.784 | 11721.761 | 208db10c |
| 06:05:36 | 100352 | 5558.090 | 10908.514 | 364c0b73 |
| 06:21:09 | 100352 | 5398.305 | 11141.938 | 364c0b73 |
| 06:48:45 | 100352 | 5706.116 | 10804.147 | c7699331（14:48 掉卡那次） |
| 09:01:33 | 100352 | 5591.511 | 10228.038 | c7699331 |
| 09:29:16 | 102400 | 5792.543 | 10818.069 | 5ebfa574 |
| 09:48:32 | 102400 | 5617.331 | 11067.559 | ee86cd0c（当前） |
| 09:59:45 | 104448 | 6974.413 | 8635.556 | 316fe047（重叠回退前） |

注意：不同行的 token 数不同（检查点长度不同），不能直接横向比较 tokens/s。

## 3. 当前库（ee86cd0c）单次命中的原始事件（102400 token）

    cache_load_phase blocks=400 push_ms=20.3 parse_ms=0.0 dispatch_ms=7.5 join_ms=1632.7 loop_ms=1662.1 prefetch_window=48
    cache_read_profile path=routeB disk_ms=7608.8 digest_ms=14.2 extract_ms=11604.8 records=517 record_mb=3741.9 extract_calls=3616
    cache_h2d_profile tokens=102400 state_ms=135.029 readmany_ms=369.988 assemble_ms=1876.611 h2d_ms=800.271 copy_ms=3.297 sync_ms=0.004 span_copies=52428800 head_copies=0 entry_heads=1 target_heads=1 span_bytes=32768:409600 total_ms=3384.814
    cache_publish_profile identities=102400 pages=800 identities_ms=200.329 lease_ms=233.125 callback_ms=484.900 adopt_ms=402.589 commit_ms=710.858 commit_prepare_ms=526.411 commit_alloc_ms=150.985 commit_mutate_ms=7.351 commit_trim_ms=0.058 total_ms=2110.024
    cache_import_profile pre_publication_ms=3385.710 l1_publication_ms=2215.436 elapsed_ms=5601.146
    cache_restore_profile tokens=102400 read_ms=3632.959 import_ms=5617.331 total_ms=9252.266 verified_payload_bytes=3495151955
    cache_result source_tier=L3(SSD) promoted_to=L1 source_tokens=102400 effective_reused_tokens=102400 lookup_ms=175.404 read_mib_s=917.499 restore_tokens_s=11067.559

来源：logs/debug-user-deploy-20261016-r8.raw.log，UTC 2026-10-18T09:48:32。

## 4. 分解与解释

- read 3632.959 = 盘（线程累加 7608.8 ÷ 16 ≈ 2.3 s 墙钟）+ 对象 SHA-256（11604.8 ÷ 16 ≈ 1.2 s）+ 少量固定开销；两段在 fetchGrouped 内串行。
- load_phase：主线程 400 块只花 28 ms（push+dispatch），join 1632.7 ms 是在等预取窗口；循环前还有约 1971 ms（首窗同步预取 + state）。
- h2d：assemble 1876.6 + h2d 800.3；span_bytes 直方图只有 32768:409600 一档。
- publish 2110.0：commit 710.9（prepare 526.4、alloc 151.0）、callback 484.9、adopt 402.6、lease 233.1、identities 200.3。
- 未归因约 0.3–0.4 s 在计时点之间。

## 5. 实验台账（含提交、库、结果、处置）

| 实验 | 提交 | 库 | 结果 | 处置 |
| --- | --- | --- | --- | --- |
| 块解析/state refs 并入预取 | 16067217 | 422eddcd | 7 个 root T0 1.28–1.60x；真实 read 5.37→3.4–3.6 s | 部署，保留 |
| H2D 分段 | 8121677d | a9a3abf0 | 首次量化 2.6–2.7 s | 保留 |
| 同构整块拷贝 | c4b801aa | a617a487 | 条件不命中，kv 不变 | 保留但无效 |
| head 段整块拷贝 + 计数 | 0ed6023e | bd187fee | span_copies 命中，kv 2733.9 ms | 保留 |
| 去零初始化 | d0345a39 | b8699424 | kv 2733.9→2446.9 ms（-287） | 保留 |
| group 累加计时 | 74d71da2 | 364c0b73 | readmany 355/assemble 1279/h2d 783 | 保留 |
| identity 判定放宽 | 3a6a9371 | 208db10c | assemble 无变化（1813） | 保留但无效 |
| span 字节直方图 | 1de61fdc | b545e969 | 32768:401408 | 保留 |
| scratch 复用 | 6a4be845 | c7699331 | assemble 无收益；14:48 GPU0–4 掉驱动 | 回退，禁用 |
| read disk/digest/extract 计时 | 14b53d27 | 5ebfa574 | disk 7608.8 / extract 11604.8 | 保留 |
| load_phase 常开 | 67da7baf | ee86cd0c | join 1632.7、loop 1662.1 | 保留（当前库） |
| A/B 重叠 | d6537018 | 316fe047 | read 3633→5118，disk/extract 翻倍 | 回退（989be2bc） |
| CanonicalKey 并行预计算 | 未提交 | 未构建 | T0 2.56M 身份 2.2% | 否决，改动撤回 |

## 6. GPU 掉卡事故（2026-10-18 14:48）

- 库 c7699331（scratch 复用）部署中；请求 100352 token，restore 成功（5706 ms / 913 MiB/s）。
- 随后 prefill：FastllmCudaHalfPagedAttentionBatch: plan synchronization failed: unspecified launch failure。
- 接着 CUDA error = 100, cudaErrorNoDevice；nvidia-smi 报 GPU0–4 Unable to determine the device handle。
- 宿主恢复后 GPU0–4 重新可见；未再复现。
- 结论：未经 T1 证明 H2D 同步性的 host 缓冲复用不得上线。证据见 logs/debug-user-deploy-20261016-r8.server.log 14:48 段与 raw 同段。

## 7. 硬件实测（可复现）

- CPU：Intel Xeon E5-2696 v3，18C36T，AVX2，无 sha_ni、无 avx512（grep -c sha_ni /proc/cpuinfo = 0）。
- Digest 速率探针：build/host-probes/digest-rate-20261018/digest_rate 256
  结果：337.4 MB/s（1T）、2.86 GB/s（16T）、4.62 GB/s（32T）。
- OpenSSL：sha256 468 MB/s，sha512 666 MB/s（1.42x）。
- SSD：DAPUSTOR DPH311T4T003T8；dd if=<大文件> of=/dev/null bs=4M count=512 iflag=direct → 2.9 GB/s；恢复时 nvme_diskstats 峰值 1.61 GB/s。
- 账本探针：build/host-probes/ledger-t0-20261018/probe2 20000 128 0 → 2.56M 身份 commit 13.8–14.1 s（5.4–5.5 µs/身份）。

## 8. 未证实/未知（不要当结论）

- assemble 总拷贝字节：32768 × 409600 ≈ 12.8 GB 是推断（含 TP 复制假设），未加真实 memcpy 字节计数。
- 预取内部 A/B 各自的墙钟：只有线程累加值，没有分开的墙钟。
- publish 每身份 5 µs 的具体热点：已排除 key 哈希，剩余在 ledger map/record。
- 读盘与哈希重叠的真实上限：需要固定总线程的有界流水验证。

## 9. 下一步（按证据强度，一次只做一个）

1. 读：有界 8+8 流水（总线程 16 不变），T0 先验证线程数不翻倍。
2. 发布：分片并行提交，用 ledger 探针离线验证。
3. assemble：先加真实 memcpy 字节计数，再决定。

## 10. 关键文件

- contract：docs/request-observability-contract-20261016.md（29 节=当前，28=上一窗口回退）
- 交接：AGENT_HANDOFF.md（末尾 18:15 节）、TASK_STATUS.md
- 提示词：docs/request-observability-next-window-prompt-20261018c.md
- 经验：/mnt/nvme/LLM/0925/EXPERIENCE.md（2026-10-18 上午 8 条 + 傍晚 9 条）
- 原始日志：logs/debug-user-deploy-20261016-r8.raw.log / .server.log
- 监控脚本：build/request-observability-20261016/host-probes/user_deploy_monitor_20261017T102123.py
- 启动脚本：logs/user-deploy-monitor-20261017T2035Z/launch-20261017T2035Z.sh

## 11. 纪律

不自动启停/部署；任何 restart/deploy 需用户逐字指令；动作先写 logs/actions.jsonl；构建 -j30 + SM75；重建前移库保 inode；一次只改一个变量；没实测不报数字；失败立即停并报告。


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
