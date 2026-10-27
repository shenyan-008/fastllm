> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 本旧提示词不再作为接手指令；请复制20261020的新提示词。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口完整接续提示词（2026-10-17）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

唯一方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)。当前接续见27节；下面代码块可完整复制给下一AI。文档checkpoint以当前分支最新HEAD为准。

```text
接手 /mnt/nvme/LLM/0925 的 FastLLM 请求观测与 SSD 恢复性能任务，继续当前分支、现有代码和用户服务现场。先阅读文件并核对 Git，不覆盖任何新提交或未提交改动。

源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
分支：fix/pstate-accesslog-silent-20261015
当前产品实现/测试：5e4b53c6（SSD→L1 发布重复扫描修复和 native raw 分段计时）。
此前 B02 修复：f5d11ca4；B01：22611e85。文档 checkpoint 以 git log -1 和本窗口交付信息为准。

【先读，唯一权威方案不要读错】
1. /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md
   当前计数看25节；实现/构建/隔离证据看26节；最新用户实测、现场、下一步和限制看27节。11–24节保留历史时态，不能把旧的“尚未实施native速度”当当前状态。
2. /mnt/nvme/LLM/0925/AGENTS.md、源码 AGENTS.md、AGENT_HANDOFF.md、TASK_STATUS.md、docs/request-observability-handoff-20261016.md、docs/request-observability-next-window-prompt-20261016.md。
3. 流式定位 /mnt/nvme/LLM/0925/logs/actions.jsonl 本任务最近记录，不整份输出。
每次行动（包括读取、命令和修改）先实时落盘 actions.jsonl；记录失败即停止。先执行 git status --short --branch、git diff --check、git log -5 --oneline。

【用户当前最高优先级：B21 性能 P0，仍未达标】
用户已明确：4269.352 token/s 仍然不够。继续优化真实 SSD→GPU 恢复速度，先查应用层读取与 L1 发布的剩余开销；不能把已有约8.18倍的日志改善当作验收通过，不能自行设定或降低性能阈值。
已修的平方级重复查询不要重复修、不要退回。当前 5e4b53c6 将成功路径的全前缀查询变为每manager前后各一次，保留真实页身份、producer event、generation、pin、L2 lease、原子 CommitL1Batch 和完整回滚。

【已捕获的真实用户原配置请求，不必要求用户重发或再跑长上下文定位】
请求 ID：fastllm-Qwen3.8-27B-FP8-9323f59421b949d89a873118d03381f7
2026-10-17 18:24:23–18:25:06 Asia/Taipei；输入121256，L3→L1复用117760，未命中并prefill3496。
cache_restore_profile：read_ms=18478.005，import_ms=9102.611，total_ms=27582.640，verified_payload_bytes=4001236655，imported=1。
cache_import_profile：pre_publication_ms=3239.330，l1_publication_ms=5769.274，elapsed_ms=9008.604，scope=through_l1_publication。
cache_result：read_mib_s=206.509，restore_tokens_s=4269.352。pre_publication_ms不是纯H2D或CPU拼装分项，不可继续伪拆。
prefill_speed=647.980 tokens/s、elapsed_ms=5395.226，只代表3496-token未命中尾部，不能当整段无缓存反事实速度；request_total_average_tokens_s=15.06，与native decode分源。
native/API完成事件均为647 output，native=1 prefill生成+646 decode，最终native_decode=70.173 tokens/s；request_finished status=ok，elapsed_ms=42969.2。原HTTP响应/状态码未单独采集，不冒称本次有HTTP200原始证据。
旧请求 a2b4aaff55034db7809a9f656b5edd7c：109568复用，214.397MiB/s，Import193207.231ms，总恢复约209.8s，522.233token/s。请求长度/内容不同，不是严格配对性能测试。
没有后续第二个用户请求的完成证据；不能把隔离L1复用结果冒充用户本次续聊已验收。

【原始证据与下一步可复用数据】
原r8 raw：/mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log；同名.server.log也保留。
用户部署/监控：/mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261017T102123Z
  ready-loaded-service.json、predeploy-log-boundaries.json、native-events.jsonl、resource-samples.jsonl、new-raw-since-deploy.log、complete-direct-user-command.txt。
最新交接证据：/mnt/nvme/LLM/0925/logs/ssd-handoff-20261017T105140Z
  user-request-events.json、restore-resource-bracket.json、verified-process-scene.json、scene.json。
2秒采样的恢复括窗：10:24:21.716–10:24:51.634 UTC，29.918s，server rchar增31656104218 bytes，read_bytes增4615098368，而verified payload4001236655。窗口含读取+Import及邻近工作，是重复逻辑读/校验的线索；rchar/read_bytes/NVMe计数口径不同，不能伪称纯SSD速度或已证明单一根因。
监控曾持续采集，但初次请求分析在用户催促后才进行；后台采样不等于AI持续分析。接手立即查看最新完成/进行中请求并阶段汇报。

【服务现场：必须重新只读核对，不自动启停】
2026-10-17 10:52:53 UTC / 18:52:53 Asia/Taipei快照：user server70894、colorizer70895、8080监听，GPU0–4有模型显存、空闲P8；GPU5–9当时空闲。实际进程maps/inode与新库一致。
监控PID72284，每2秒采样，从启动起最多3600秒，约19:22 Asia/Taipei到期；核对实际进程argv/最新采样/monitor_finished，不因PID存在就认定仍采样，也不要再承诺无限期持续监控。监控退出不会停止服务。
本代理已按用户明确授权启动原8080服务，没有再停止；隔离18080测试服务已停止。新窗口不要依赖上一AI的工具PTY/session id，不自动重启用户服务或重发长请求。

【源码锚点与调研顺序：先完整自审，最小可合并批次】
1. src/utils/disk_prefix_cache.cpp：V4ReadRecordCached约2649、Impl::ObjectBytes约4260、V4LoadThreads约5485、LoadWithIdentity约5495、dispatchObjectReads约5642。检查按物理record/offset合并读取、跨对象/跨worker重复整record读取与校验、thread_local记录缓存的生命周期、每块线程创建、SQLite/catalog/JSON/对象表开销；这些是待验证线索，不是全部已证实根因。
2. 当前v4加载用 FASTLLM_PREFIX_CACHE_LOAD_THREADS（默认8）；不要误以为调整 FASTLLM_PREFIX_CACHE_IO_THREADS 就控制了所有v4读取。CAPTURE_TRACE的worker thread_local计数不能当完整墙钟分账，需核实聚合口径。
3. src/models/qwen3_5_spill.inc：DescribePagedPrefixPages约137、PublishDirectPagedPrefix约1497；include/utils/prefix_cache_page_ledger.h：CanonicalKey、CommitL1Batch约384。检查已消除全前缀重扫后剩余canonical key构造/复制、map分配、ledger批次与末尾调试Find副本开销，保留身份/租约/原子性。
4. src/models/qwen3_5_persistent.inc：Import、约3889页级H2D；cache_restore_profile约3153、cache_import_profile约3954。仅凭9.1秒Import不能断言H2D是主因，应先拆解现有CPU/T0可复现开销。
5. 官方参考已读取并列在唯一方案26.4：vLLM前缀block、SGLang HiCache、LMCache、NVIDIA GDS。GDS只是可选传输技术，不自动取消校验，也可能退回CPU路径。当前未接GDS，未改v4格式，未证明本机兼容；PCIe3.0x4不能保证持续4GB/s。

【构建、验证与部署】
固定build：/mnt/nvme/LLM/0925/build/request-observability-20261016
库：/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so
SHA256：a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b
已通过：生产发布T0（含原查询算法控制）、SM75 make-j36构建、7168-token隔离GPU L3恢复及后续L1；host43通过/1既有skip。证据 /mnt/nvme/LLM/0925/logs/ssd-publication-fix-20261017，隔离实机live-100843。不能说全L2/全生命周期矩阵已通过。
无源码变化不重建、不重复已通过P0。修改前先自审，用host/T0优先提前复现，必要时用压缩T1；控制变量和关联测试收敛一次验收。源码自审完成后才沿用现Cache构建，先查同build无其他构建，显式 cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015，再 make -j30 fastllm_tools。
构建只进build，运行证据只进logs；代理实机输入只从 /mnt/nvme/LLM/0925/测试 取并先记录大小/mtime/SHA/解析范围；SSD仅进 /mnt/nvme/LLM/0925/SSD。隔离SSD不能与用户SSD混用。
原用户完整直接命令见唯一方案27节及 user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt；保留GPU0–4、8080、user两处mode、原SSD /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016、原r8日志和818688容量，不加8192/16384限制，不替换服务包装脚本。

【不可丢失的规则】
user永远是debug/raw严格子集，任何新增/修复指标必须先native/debug/raw真实产生和验证，再投影；禁止user独立查询/计数/计时/合计/猜数/补0/重tokenize。颜色不改，ready前加载原样透传，raw/server无ANSI。Vision embedding HIT/MISS与Prefix KV严格分开。
当前未闭环仍16项=确认10+待核查5+性能门禁1。B21仍P0；B02核心门已修但原配置第二→第三时序仍未闭环。其他项目看25节，不扩展成一次实现所有功能。
SSE写出测速、reasoning/answer token分账已取消，不恢复、不问A/B、不猜边界。旧严格HTTP +0.734%失败不重试、不放宽，不声称零回退。
禁止push/reset/clean、修改受保护fastllm/master或旧build、覆盖历史日志/SSD；禁止以取消校验、跳过缓存、多算prefill、额外模型forward/GPU同步/SSD读/大块复制换取命中或表面速度。
不要运行旧p0_supervisor.py的main，不跑100K/147456/256000定位；官方源码已在 fastllm-official-upstream-20261017 独立调研目录，必要网络允许代理192.168.3.247:42049。
失败/重复失败/无有效进度/预见性失败立即汇报并停止同一路径；阶段保存中文本地Git checkpoint（git-commit-zh-split），不push。新窗口交付区分实现、构建、host/T0/T1、用户实测、仍未达标项和实际服务操作。
```
