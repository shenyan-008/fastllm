> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

# FastLLM 请求观测 off/user/debug 方案、实施计划与验收合同

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

> 当前部署：5fb9a761/ac560cb1，服务245447，监控246359；等待用户实际请求。后续构建成功直接部署监控，授权见LIMITS.md。

本文是本任务唯一权威方案文档。所有实现、验收、交接和新窗口工作都以本文为准；其他相关文档只记录当前 checkpoint 或引用本文，不重复定义方案。

当前接续先看27节：用户117760-token实测4269.352 tokens/s仍未达标，B21保持P0；25节维护16项未闭环。早期章节保留历史时态，不能取代27节最新事实。

## 1. 最终目标

在既有 P-State 静默修复上增加可选请求观测，不污染默认 FastLLM：

- `off`：默认关闭，保持原 FastLLM 行为、原日志、原字段和原输出顺序。
- `user`：基于 debug/raw 原始时间线的严格投影，只显示用户需要的真实信息并着色。
- `debug`：ready 之后保存并显示完整无损原始推理时间线，用于 AI 排查。
- 模型加载、warmup、NCCL、KV、DFlash、Prefix/SSD 初始化在三种模式下原样透传。
- `server.log` 和 raw 日志永远是纯文本、无 ANSI。

## 2. 加载与推理边界

从进程启动到 `INFO:     Uvicorn running on ...`：

- Namespace、权重、GPU、NCCL、warmup、KV、DFlash、Prefix/SSD 初始化原样输出；
- 不过滤、不摘要、不重排、不翻译、不着色；
- `off/user/debug` 都不能改变加载行为。

ready 行之后才进入请求观测规则：

- debug 保存完整 raw timeline；
- user 从 raw timeline 投影；
- off 不产生新的观测输出。

## 3. 原始事件合同

每条 raw 事件必须保留：

```text
seq
timestamp_monotonic_ns
timestamp_utc
source
public_request_id
native_handle（如有）
category
event
原始字段
```

`seq` 和 monotonic 时间用于真实排序；UTC 时间必须在事件产生时记录，不能由 colorizer 的到达时间伪造。

raw/debug 是唯一事实源。user 不能先删除、合并、重排或改写 raw，再把结果当作原始事实。

## 4. 用户模式必须显示

ready 后 user 终端显示以下真实信息：

- 请求开始、公开 request id；
- Prefix L1 GPU 命中/未命中；
- Prefix L2 主机内存命中/未命中；
- Prefix L3 SSD 命中/未命中；
- 完全未命中 `MISS`；
- 命中 token、未命中 token、提升目标；
- L1 前段 + L2 后段的分段数量；
- Vision L1 命中/未命中、恢复、编码耗时；
- SSD lookup/read/restore/promote 耗时；
- SSD `read_mib_s` 和 `restore_tokens_s`；
- prefill token 数、耗时、速度；
- first token/TTFT；
- 原生推理生成速度，明确标为 native decode；
- 工具调用；
- 完成状态、EOS/失败原因、输出 token 数、总耗时；
- 警告和错误。

用户模式不显示 DFlash 每位置接受率、scheduler 内部状态、页池/ticket 细节和逐阶段 SSD tracing。

## 5. Debug 模式必须显示

debug 必须保留并显示上述全部 raw 信息，以及：

- DFlash draft/accepted/accept rate；
- scheduler alive/pending/context usage；
- 旧 `[Prompt]`、`[Decode]`、内部 batch 统计；
- L1/L2 candidate、busy、duplicate owner、first gap；
- SSD manifest、checkpoint、read/import profile；
- 原生 handle、ticket 和底层 tracing；
- Python callback 速率和请求总平均速率，明确标注各自来源与窗口。

## 6. 缓存语义与分段账本

- L1：GPU paged KV 页；
- L2：L1 溢出的主机内存页；
- L3：SSD durable checkpoint；
- MISS：没有可用缓存。

L2 是 L1 的容量扩展，不是互斥的完整缓存。一个请求可以是 L1 前段 + L2 后段：

```text
l1_resident_tokens
l2_host_tokens
combined_local_tokens
l2_promoted_tokens
```

同一个 token 只能计一次。L2/L3 提升到 L1 后，来源仍然分别是 L2/L3，不能重复计成 L1。

每个缓存段至少记录：

```text
source_tier=L1|L2|L3|MISS
promoted_to=NONE|L1
source_tokens
effective_reused_tokens
lookup_ms
restore_ms
read_mib_s（L3 有真实值时）
restore_tokens_s（L3 有真实值时）
```

L2 查询还必须记录：

```text
l2_query_status=ok|busy|disabled|incomplete
l1_resident_tokens
l2_host_tokens
combined_local_tokens
duplicate_pages
first_gap_page
```

try-lock busy 不能伪装成 0 命中或 MISS。duplicate owner 不能计入有效缓存。

## 7. 多模态缓存规则与已修根因

多模态有两套独立缓存：

1. 文本/KV Prefix：L1/L2/L3/MISS；
2. Vision embedding：Vision L1 命中/未命中/恢复/编码。

以下是已定位并修复的历史根因，不能当作当前 P0 仍未完成：

- 纯文本 L1 页使用普通页 key；
- 多模态页使用 `qwen35-image-prefix-v1`；
- 图片位于候选缓存前缀之后时，SSD `Prefix()` 不把后续 image span 加入候选 key；
- 因此同一文本前缀可能出现纯文本 L1 不命中、L3 SSD 命中。
- 页 key 修正后，Qwen3.5 线性状态 snapshot 仍按完整 `mediaPageKeys` 向量身份比较；尾部追加图片会使前置文本快照被拒绝，导致可用 L1 长度误归零。`22611e85` 增加独立 snapshot prefix identity，将捕获、L1/L2 finder、SSD Import 接到同一规则。

实现要求：

- 图片在缓存前缀之后、位置仍是普通文本位置时，前置页继续使用纯文本 L1 key；
- 图片页及图片之后继续使用多模态 key；
- user/debug 显示 Prefix 层命中和 Vision 层命中，不能合并成一个“图片命中”。

本项实现已在 `22611e85` 完成，受控短跑及用户真实图片请求证据见第 11 节。它没有修复第 8 节的速度统计，也不代表全部缓存分层/观测显示合同已验收。

## 8. 速度口径

用户最新明确：真实输出速度是模型在推理时实际生成 token 的速度。用户终端显示底层 native decode 数据。

原生推理输出速度的来源要求：

- 计数来自底层实际提交的生成 token；DFlash/MTP 只计最终接受并提交的 token；
- 未接受的草稿、EOS/停止控制 token、未完成预填的占位采样结果不能混入输出 token 数；
- 时间来自原生生成阶段的单调时钟窗口；SSD 恢复、模型加载和 prefill 单独记录；
- 保留原始窗口、token 数和耗时，投影只显示原始记录；
- 没有可靠的原始计数或耗时就省略或显示 `unknown`，不能猜测或打印伪造的 0。

以下数据必须分开：

- native decode tokens/s；
- Python callback tokens/s；
- request total average tokens/s。

Python callback 和请求总平均速率只作为单独标注的诊断字段，不能冒充 native decode。此前的 SSE 写出边界测速方案已按用户最新定义取消；不实现 `server_sse_write_tokens_s`。

## 9. 思考 token 与回答 token

用户已明确：只有模型/后端直接提供可靠的原生思考/回答分账数据才做。当前源码路径只提供一条生成 token-ID 流，没有独立的原生分账字段，因此本功能标记为不做，不再作为验收阻断项或询问用户 A/B 选择。

不自定义 `<think>`/`</think>` 边界计数、不重新 tokenize、不用总数相减、不新增 `reasoning_tokens`/`answer_tokens`，也不把现有协议默认的 `reasoning_tokens=0` 当成测量事实。已有模型输出文本及对话模板功能保持原有用途。

## 10. 颜色

颜色只能改变终端副本：

- 缓存相关（L1/L2/L3(SSD)/MISS、L1/L2 可复用前缀、恢复前缀缓存、缓存容量）：统一黄色系；
  L1 用亮黄、L2 用中金、L3/SSD 用最深金；恢复前缀缓存用浅黄，缓存容量用浅金，MISS 用橙黄；
- Vision：单独色系（45），不参与缓存黄；
- Prefill：蓝色系；首 token 耗时（TTFT，含缓存恢复+视觉+预填充+首解码步）在终端归入此蓝色系；
- Native decode：绿色系；
- Tool：洋红色；
- Finished：白/绿色；
- Warning：橙黄色；
- Error：红色。

缓存 MISS 是正常结果，不使用错误红色；SSD 校验失败、恢复超时才是警告/错误。

## 11. 当前 checkpoint 与状态

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 多模态 P0 实现 checkpoint：`22611e85`（修正多模态前置文本快照身份）。
- 相关测试 checkpoint：`561950d1`；此前完整回退 checkpoint：`11aa3628`。
- 最新交接文档提交以当前分支 `git log -1 --oneline` 为准；文档提交不代表新的产品实现。父基点为 `eff034157332565b4a9e845159bd784b908a7b9f`。
- build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`
- P0 动态库 SHA256：`cb5e0bf05ee483f4477e46e227295f0d74ea08333586cd4d3fe621c030a2e440`
- 最新完整构建日志：`/mnt/nvme/LLM/0925/logs/build-multimodal-p0-20261017T004350Z.log`；构建收据为同名 `.json`。用户明确要求在原目录再次构建，本次是增量构建，库 SHA256 不变；没有需要重编译的源码。
- 构建：SM75、`make -j36 fastllm_tools`、`[100%] Built target fastllm_tools`、`error_count=0`。

已完成的 P0 批次只处理多模态追加图片后前置文本误走 SSD；不得以额外预填充、SSD 读、GPU 同步或大块复制换取命中。本轮仅更新交接文档。原生推理速度仍是未完成的下一待办，不得把 P0 阶段的临时范围限制当作永久禁止继续速度修复；具体接续按第 12、14 节和新窗口用户指令执行。

P0 已实现并通过原有无 GPU 验证：

- 独立 snapshot identity 使图片位于候选之后时匹配已有文本快照。
- 图片在候选内时仍严格匹配图片 key、位置、摘要、token、provenance 和 MTP/DFlash 状态。
- 捕获、L1 finder、L2 finder 和 SSD Import 使用同一身份规则；查询不重新哈希、不分配、不读 SSD、不增加 GPU 同步或大块复制。
- identity host probe、实际生产 finder 抽取 T0、既有五组 host 文件测试通过；收据：`/mnt/nvme/LLM/0925/logs/host-p0-batch-receipt-20261017.json`。

本轮自审纠正：现有 `Prepare()` 已先查询本地 L1/L2，排除长度不超过本地候选的 SSD；导致本次 P0 的是有效 L1 长度被身份检查错误归零。更长 SSD 的 Import 会 pin 并复用重叠 L1 页、跳过重叠 H2D。不能把 `localLength > 0` 改成无条件提前返回，否则可能把 SSD 可恢复的后段变为额外 prefill。该粗暴策略未实施；不将现状宣称为“任意短 L1 都禁止更长 SSD”的严格顺序验收通过。

最新授权执行结果（2026-10-17）：用户明确要求在原目录构建，然后启动之前 debug 实测命令。修正第三方编译配置后的无 GPU T0 通过，随后执行一次隔离 debug 短跑；没有重跑旧性能失败路径。

- host/T0 日志：`/mnt/nvme/LLM/0925/logs/p0-roundtrip-authorized-20261017T004423Z-8d14a5.log`；同名 `.json` 收据 `passed=true`、`exit_code=0`。覆盖实际 finder、张量消费后 spans 身份、真实 Save/LoadPrefetchContext 序列化往返和错误身份拒绝。
- 可提前复现判定：身份、finder 和序列化在 CPU 完成；真实 Capture/Import、GPU 页消费及追加图片复用才进入实机。小规模配置为 8192-token 池、checkpoint interval 256、每请求 32 个输出 token；没有跑长上下文或 L2 压力矩阵。
- debug 实测目录：`/mnt/nvme/LLM/0925/logs/p0-restart-only-20261017-r1`；总命令日志：`/mnt/nvme/LLM/0925/logs/p0-restart-only-20261017-r1-command.log`；完整判据：目录内 `restart-only-verdict.json`，`passed=true`。
- 复用已有专用 SSD seed：`/mnt/nvme/LLM/0925/SSD/p0-live-remaining-20261017-candidate`；无重新 seed 请求。GPU 0–3 为 backbone TP，GPU 4 为 DFlash，端口 18080，`FASTLLM_OBSERVABILITY_MODE=debug`。
- `/proc/<pid>/maps` 和库 SHA256 已核对：实际加载本节指定的 build 动态库。

本批五个 HTTP 请求均为 200，底层记录和 API usage 一致：

| 请求 | Prefix 来源 | cached_tokens | missed_tokens | Vision |
| --- | --- | ---: | ---: | --- |
| 重启后 text-A | L3 → L1 | 3072 | 12 | 无 |
| 同一 text-A 重放 | L1 | 3072 | 12 | 无 |
| 同一真实 assistant 历史追加图片 1 | L1 | 3072 | 1590 | MISS |
| 重复图片 1 | L1 | 4096 | 566 | HIT |
| 更换图片 2 | L1 | 3072 | 1590 | MISS |

三个图片请求均无 `request-restore-begin`，没有重新读取 SSD 恢复前缀。换图没有复用包含旧图片的页，按真实 image span 页边界验证。首次 L3 记录为 `source_tier=L3 promoted_to=L1 source_tokens=3072 effective_reused_tokens=3072 lookup_ms=1.435 restore_ms=415.423 read_mib_s=375.731 restore_tokens_s=3132.587`。

原始证据在实测目录的 `candidate/` 下：`candidate-restart-only-raw.log`、`candidate-restart-only-server.log`、`candidate-restart-only-terminal.log`、`candidate-restart-only-loaded-library.json`、逐请求 `p0-restart-*-result.json`。受控 raw/server/colorizer raw 逐字节一致且无 ANSI，终端副本有颜色。隔离自有服务在该次验收结束时已停止；这不代表之后用户没有自行启动服务。总命令日志没有 stdout 时，应查 actions、子进程原始日志、exit code 和 verdict，不得用空文件推断未执行。

用户自行部署后的真实图片请求证据：

- 请求：`fastllm-Qwen3.8-27B-FP8-d910568d86354fd49c736f0f02c974a4`，2026-10-17 09:07:36–09:07:48（Asia/Taipei）。
- 原始日志：`/mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log`，本轮核对位置为 8074–8115 行；请求 ID 是持续追加日志中的定位依据。
- `images=1 video=0`，输入 42566 token；`l1_resident_tokens=39936 l2_host_tokens=0 combined_local_tokens=39936 l2_query_status=ok duplicate_pages=0`。
- 实际来源 `source_tier=L1 promoted_to=NONE effective_reused_tokens=39936`；未命中输入与实际 prefill 均为 2630 token；该请求无 SSD restore，L3 复用为 0。
- Vision `hit=0`，图片处理耗时 3121.867 ms；前置文本继续命中 L1。请求正常 EOS，`status=ok output_tokens=521 elapsed_ms=11533.9`。
- 同一 L1 结果重复打印两次属于已知日志缺口，实际复用仍为 39936，不将其累加。
- 本轮只核对用户已有日志并保存本地 Git checkpoint，没有新推理、构建、服务操作或产品代码修改。

最新服务现场只读快照（2026-10-17 01:19 UTC / 09:19 Asia/Taipei）：

- 用户原日志证明 PID 185227 曾于 08:59:51 ready，使用 818688-token 池和第 13 节原 SSD；用户服务实际曾启动/重启，不能继续沿用初始交接的“服务未重启”。
- 现场检查时 `/proc/185227` 已不存在，没有检测到 FastLLM server/colorizer，8080/18080 无监听，GPU 0–9 显存与利用率均为 0。
- 用户日志最后修改为 09:07:53，未见正常 shutdown 尾行，停止原因未知；不能写成已证实崩溃或由本代理停止。
- 磁盘动态库 SHA256 仍为本节值。受控验收进程有加载映射证据；用户进程已退出，无法补查其历史映射，不能用磁盘文件哈希冒充历史进程映射。
- 证据：`/mnt/nvme/LLM/0925/logs/handoff-scene-audit-20261017/scene-read-only.log`、`artifact-integrity-and-recent-logs.json`、`latest-user-debug-log-audit.json`。以上是时间快照，接手必须重新只读检查，不自动启动/停止服务。

状态边界及历史记录：

- 多模态追加图片 P0 的本批 debug 功能验收通过。未把该结果扩展为 off/user/debug 全矩阵、L2 压力、完整观测合同或全配置验收通过。
- 既有配对 HTTP 墙钟中位耗时增加约 0.734%，严格门禁失败。不能据此证明 native decode 因果退化，也不能宣称零性能损失；原始证据：`/mnt/nvme/LLM/0925/logs/p0-precise-scope-20261017/strict-performance-gate.json`。本次没有重跑该路径或擅自放宽阈值。
- 新增往返 T0 的首次失败日志保留：`/mnt/nvme/LLM/0925/logs/t0-snapshot-source-compile-20261017T003908Z-028bb01f.log`。原因是测试将第三方 json11 警告升级为错误；第三方选项已分离，在本轮新授权下验证通过。
- raw 中 L1 `cache_result` 仍有 Prepare/Restored 重复事件，表中只引用 API usage 和每次实际采用的前缀长度，没有将重复事件求和。Vision restore 原文仍为 `L1(GPU/RAM)`，不把该旧文案当成 GPU 驻留证明。这些显示缺口未混入 P0 修复。
- 未修改 `fastllm/master`、旧受保护 build，未覆盖既有原始日志；本轮没有新增产品源码改动。

当前部署必须使用用户确认的第 13 节完整原命令，保留原 SSD 和日志路径。此前给出的 `deploy-p0-22611e85.sh` 会新建 SSD 目录，已经被用户纠正，不再作为当前部署入口；不得在新窗口重复建议更换缓存现场。

完整请求观测任务仍有 native decode 计数/计时、缓存显示等缺口，未纳入当前 P0 批次。SSE 写出测速、reasoning/answer 分账保持取消。

尚未完成的工作分为实现缺口与验收缺口，不由当前 P0 成功推定通过：

- 实现：native 提交 token 计数及生成阶段计时、Python callback/native 字段来源分离。
- 实现：同一 L1 命中重复事件、L1+L2 混合来源账本在 Restored 路径被覆盖的风险、L2 busy/disabled 的真实状态传播、Vision CPU/HOST 缓存的准确层级文案。
- 实现/合同核对：user 加载阶段透传、native user 侧提前过滤原始事件、请求 ID 注册时序及字段、tool_call 与 request_finished 的先后顺序。
- 验收：off/user/debug 完整矩阵、L2 压力及混合分层、MISS/duplicate/gap、SSD 完整字段；已有单次 L3 恢复成功不等于全矩阵完成。
- 性能：此前严格门禁未通过，零性能损失尚未证明；不得重复失败路径或擅自放宽阈值。

## 12. 一次性实施与验收顺序

用户要求：可合并的不冲突改动必须一次完成；可合并的测试/控制/变量必须一次验收；不得一点一点拆分浪费 token。

本轮只完成文档交接，不进行剩余功能实现或验证。下一窗口接续时按此顺序：

1. 先读父级/源码 `AGENTS.md`、本文件、`AGENT_HANDOFF.md`、`TASK_STATUS.md`、handoff、next-window prompt 和 actions；actions 文件很大，应流式定位本任务相关历史与最新记录，不能将整份输出消耗上下文。每次读取/命令/写入都先落盘留痕。
2. 执行 `git status --short --branch`、`git diff --check`、`git log -5 --oneline`，核对源码、分支、已有提交和用户改动。只读检查实际服务/端口/GPU/库路径，区分历史快照与当前现场，不自动重启或停止进程。
3. 多模态 P0 视为已有实现和证据；除后续源码变化触及相关路径，不重复该批测试。优先接续用户明确尚未完成的原生推理速度显示；具体锚点和关联测试陷阱见第 14 节。其他待办依新窗口用户指令收敛，不能把交接本身当作授权一次改完所有未完成项。
4. 源码自审查先确定完整且最小的可合并批次；可一起完成且不冲突的实现/测试不得拆成多轮。真实提交 token 计数、单调生成窗口、Python/native 字段分离及必要关联测试应作为同一逻辑变更。不得为命中或显示增加额外模型计算、GPU 同步、SSD 读取或大块复制。
5. 自审确认后才构建：使用既有 build，起构建前确认同目录无其他构建，显式 SM75，`make -j30 fastllm_tools`；保留完整日志、错误计数、真实重编/增量状态和库 SHA256。无源码变化不重复构建。
6. 实机前记录可提前复现判定；可在 host/T0 复现的先做，必要 GPU 路径采用压缩 T1/最小短跑。测试输入只从 `/mnt/nvme/LLM/0925/测试` 读取并先记录哈希/大小/mtime/解析范围；各根目录用途不得混用。完成获准范围内不冲突的一次性验收，逐项区分“已实现/已验证/未验证”。
7. 用户部署只用第 13 节原命令。隔离验证命令、8192 容量和专用 SSD 都不是用户部署命令；不得换用户 SSD、改原 r8 路径或用包装脚本替代直接命令。
8. 阶段性汇报并保存中文本地 Git checkpoint，不 push。失败、重复失败、无有效进度或预见性失败立即汇报并停止；不重试同一失败路径。真正存在需要用户决定的口径/阈值/性能冲突时停下来，不能自行拍板；已经授权和取消的事项不重复询问。
9. 旧 `+0.734%` 严格性能门禁仍失败，不能原样重跑或降低阈值，不能将新功能短跑通过写成零性能损失。后续需要性能验证时，先明确验证方案；如需改变用户既定门禁，必须由用户决定。

禁止 reset、clean、push、修改 `fastllm/master`、覆盖旧 build/SSD、跑 147456/256000 长跑或扩展无关功能。

验收矩阵必须一起覆盖：off/user/debug、L1 GPU、L2 主机、L3 SSD、MISS、L1 前段 + L2 后段、token 不重复、多模态前置 L1、Vision L1 命中/未命中、SSD 恢复耗时与速度、原生推理输出速度。每项分别记录源码状态、host/T0/T1 证据和新库实机证据，缺一项不能称为最终完成。

## 13. 用户确认的完整原部署命令

本节保留用户确认的完整原始debug命令。当前产品5e4b53c6的原配置user部署、实际库和完整user命令见27节；原SSD、日志、GPU、端口和容量保持，以下历史命令正文不变。

```bash
CUDA_VISIBLE_DEVICES=0,1,2,3,4 \
CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONPATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages \
LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm:/usr/local/cuda-13.4/lib64:${LD_LIBRARY_PATH:-} \
FASTLLM_OBSERVABILITY_MODE=debug \
FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 \
FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_ACTIVATE_NUMA=ON \
FASTLLM_NUMA_THREADS=27 \
FASTLLM_DFLASH_DRAFT_DEVICE=4 \
FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
FASTLLM_MULTIMODAL_PREFIX_CACHE=1 \
FASTLLM_CUDA_SERVING_WARMUP=1 \
FASTLLM_PSTATE_ENABLE=1 \
FASTLLM_PSTATE_REQUIRED=1 \
FASTLLM_PSTATE_GPUS=0,1,2,3,4 \
FASTLLM_PSTATE_NVAPI_LIB=/lib/x86_64-linux-gnu/libnvidia-api.so.1 \
FASTLLM_PSTATE_IDLE_TIMEOUT_S=5 \
FASTLLM_PSTATE_CONFIRM_S=5 \
FASTLLM_PSTATE_POLL_S=5 \
FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
TMPDIR=/mnt/nvme/LLM/0925/build/request-observability-20261016/tmp \
CUDA_CACHE_PATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/cuda-cache \
TRITON_CACHE_DIR=/mnt/nvme/LLM/0925/build/request-observability-20261016/triton-cache \
XDG_CACHE_HOME=/mnt/nvme/LLM/0925/build/request-observability-20261016/xdg-cache \
/home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016 \
  --prefix_cache_disk_gb 128 \
  --prefix_cache_restore_policy always \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 4 \
  --prefix_cache_storage_version 4 \
  --prefix_cache_checkpoint_interval 256 \
  --prefix_cache_checkpoint_jobs 8 \
  --chunked_prefill_size 2048 \
  --speculative_algorithm dflash \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --speculative_num_draft_tokens 8 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  --host 0.0.0.0 \
  --port 8080 \
  2>&1 | \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/terminal_colorizer.py \
  --mode debug \
  --log /mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.server.log \
  --raw-log /mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log \
  --tty /dev/tty
```

## 14. 未完成工作的源码锚点与证据复用

以下位置基于产品 `22611e85`，行号只作定位提示，接手后用 `rg` 确认实际代码。这里记录问题与约束，不表示本轮已经修复。

### 14.1 下一待办：原生推理速度显示

| 源码位置 | 已确认缺口 |
| --- | --- |
| `src/models/qwen3_5.cpp:25901` 附近 | 在 partial prefill 和 EOS/stop/output-limit 过滤前按 `acceptedTokenLists.size()` 统计，不能当真实提交输出数；实际入队、写 allTokens/curTokens 的路径在约 26000 行 |
| `src/models/basellm.cpp:31`、37–86、510 附近 | 现有进度计数/报告与 prefill 共用窗口，handle 创建即起表；生成阶段计时尚未独立 |
| `src/models/basellm.cpp:2770` 附近 | 通用路径也在后续 EOS 过滤之前统计 |
| `tools/fastllm_pytools/request_progress.py:244` 附近 | Python callback `output_tokens_s` 仍别名为 `decode_tokens_s` |
| `tools/fastllm_pytools/request_progress.py:285` 附近 | 完成时的 `output_tokens_s` 是全请求平均，不能当 native decode |
| `test/api/test_request_progress.py:25` 附近 | 旧测试仍断言错误别名，通过不代表原生速度正确；实现修正必须同步正确的测试预期 |

修复必须符合第 8 节：只计真实接受并提交的 token，排除未接受草稿、EOS/停止控制及未完成 prefill 占位结果；保留同源原始计数和单调时间窗口；prefill/SSD/加载分开；Python callback、native decode、请求平均各自明确来源。不能靠改名字掩盖 native 底层计数/计时问题，也不能自行恢复 SSE 方案。边界真相不明时先定位，不猜测或打印伪造的 0。

### 14.2 其余已知实现缺口

- `src/models/qwen3_5_persistent.inc` 的 Prepare/Restored：L1 结果重复事件、混合来源账本被旧路径覆盖及状态传播，仍需收尾；不能粗暴禁用更长 SSD 而增加后段 prefill。
- `src/models/qwen3_5_spill.inc`：busy/disabled/incomplete、分段来源、duplicate/gap 和提升重试的完整链路仍需核对；同页不同组件分处 L1/L2 时，不能把不一致账本宣称为精确来源分账。
- `include/utils/prefix_cache_logging.h`：user 白名单位于 native 事件产生侧，完整 raw/user 投影合同仍有缺口；公开 ID 字段名和早期请求注册时序也待统一。
- `tools/fastllm_pytools/terminal_colorizer.py`：user 的加载阶段 ready gate 和三态透传待收尾。
- `tools/fastllm_pytools/openai_server/fastllm_completion.py`：native launch 与 request ID 注册时序、tool_call/request_finished 顺序待核对。
- Vision restore 旧文案 `L1(GPU/RAM)` 不能证明 GPU 驻留；实际 embedding host cache 应按真实来源命名，不能为了显示修改计算或搬运路径。

### 14.3 已有验证及不能直接复用的命令

- 五组 host 文件测试：`test_terminal_colorizer.py`、`test_request_progress.py`、`test_pstate_controller.py`、`test_prefix_cache_logging.py`、`test_image_embedding_cache.py`；收据在第 11 节。原先逐文件运行通过；`unittest test.api...` 的包导入方式曾失败，不重试该导入路径。旧测试预期不覆盖新的速度合同。
- 实际 finder / SaveLoad 往返 T0 命令（仅在相关源码变化后需要重验时使用）：`/home/sy/miniconda3/envs/fastllm5/bin/python -B test/api/test_qwen35_snapshot_source_t0.py`，工作目录为当前源码。历史脚本内部使用 `make -j36`；后续重验前须先将实际构建并发统一为 30，不得直接沿用旧值，产物位于固定 build 的 `host-probes/source-finder/<唯一tag>`，日志使用唯一 tag，不覆盖历史文件。
- 往返 T0 首次 json11 `-Werror` 失败已经修正并在新授权下通过；目前仅第三方 `json11.o` 移除 `-Werror`，实际抽取生产代码的 probe 仍保留。成功编译日志：`/mnt/nvme/LLM/0925/logs/t0-snapshot-source-compile-20261017T004423Z-e7498dd6.log`；断言程序成功时 run 日志可为空，以 exit code 和第 11 节通过收据为准，不再把它描述为待复验。
- `/mnt/nvme/LLM/0925/logs/validation-finish-20261017/p0_supervisor.py` 的 main 会自动启动 baseline/candidate perf、seed/restart 并新建 SSD，**不得直接作为新窗口入口运行**。已经通过的最小 P0 wrapper 为 `/mnt/nvme/LLM/0925/logs/validation-finish-20261017/p0_restart_only_20261017.py`，同样不能无变化重复执行；它也不能替代原用户部署命令。
- 受控 P0 SSD 是 `SSD/p0-live-remaining-20261017-candidate`，用户部署 SSD 是第 13 节的 `SSD/qwen38-observability-off-compat-20261016`。二者不能混用，不能因测试便利切换用户缓存现场。

最终阶段交付要分别给出产品/测试/文档 commit、build 与动态库 SHA256、完整构建日志、host/T0/T1/实机证据、真实字段及来源、未完成项、实际服务操作情况和完整直接部署命令。不将取消功能列为待拍板，不将文档更新或旧通过记录写成新实现/新验收。


## 15. user 精简显示批次（2026-10-17，未验收，失败即停）

用户在本窗口将优先项改为 user 模式，并再次明确：user 是 debug/raw 的精简显示子集，只显示核心数据，现有颜色不能改。当前优先级以本节和最新用户指令为准；第 12、14 节中的“原生速度下一待办”是此前交接次序，本批没有实施原生速度修复。

本地实现与关联测试 checkpoint：`2357cfbd`（WIP，不是可部署的通过版本）。源码接手基点 `b6befcd8`，接手工作区干净，无覆盖用户改动。本批改动仅处理显示链路：

- native/Python 的 user 模式保留与 debug 相同的原始诊断事件和字段；删除产生端的 user 专用过滤。原有 verbose/log-level 开关仍按原值生效。
- server.log 与 raw 保留完整纯文本；user 筛选只作用于 ready 之后的终端。模型加载、warmup、KV/SSD 和 Uvicorn ready 行原样透传。
- 投影按事件/字段白名单从单个原始事件直接选值，保持到达顺序，不合计、不重算、不补数字；现有颜色表、分类/着色函数经过 AST 对比确认未改。
- user 保留请求开始、缓存结果与本地候选状态、native prefill、TTFT、Vision 结果、工具调用、API 完成及警告/错误。native 结束事件保留在 raw/debug，避免在 user 中冒充工具解析之前的 API 完成。
- 当前 native decode 计数/计时仍不可靠；Python callback、全请求平均速度和 scheduler 混合窗口速率留在 raw/debug，本批没有将它们放进 user 作为 native 速度。不存在新实现或新验收的 native 速度字段。
- Vision 旧 `L1(GPU/RAM)` 字段保留在 raw；user 不展示该模糊驻留标签，只选真实 hit/bytes/耗时。未修改 embedding、KV、SSD、采样、调度、缓存身份或搬运逻辑。

提前复现判定与证据：

- host 足以复现 ready 门、精简字段、数值/顺序不变、颜色不变和日志完整性；T0 可直接编译生产 `FastllmEvent` 头文件并比较 off/user/debug，无需 GPU。
- 源码自审收据：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/source-self-audit.json`。
- T0 编译命令为 `make -j36`，目录 `/mnt/nvme/LLM/0925/build/request-observability-20261016/host-probes/user-subset-20261017T015751Z`；只有一个 CPU 翻译单元，不涉及 CUDA 架构或模型。编译退出 0，日志 `logs/user-mode-20261017T013751Z/20261017T015740Z-t0-native-compile-3d513b.log`。
- 新增 `test_user_observability_projection.py` 的 18 项 host/T0 全部通过，含生产 native 发射器的 user/debug 无损对比、off 无新事件；日志 `logs/user-mode-20261017T013751Z/20261017T015749Z-host-user-t0-5d8048.log`。
- 既有 request progress 文件测试 1 项通过；它仍含旧 callback 别名断言，不能用它证明 native 速度正确。
- 既有 colorizer 文件测试 8 项中 1 项失败：`test_log_stream_never_receives_ansi` 仍断言精简后的 user 终端等于完整日志，遗漏同步这条旧预期。实际失败为完整日志多保留 `plain` 行；不是 ANSI 或原始事件丢失。原始失败日志 `logs/user-mode-20261017T013751Z/20261017T015749Z-host-colorizer-f97680.log`。
- 按用户“失败立即汇报并停止”要求，已停止后续构建、T1/实机和部署，没有修正断言后重试。下一次恢复时必须先修正这条测试为“日志完整、终端是子集”，不得将本批写成全绿或 user 已验收。
- 完整失败收据：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/failed-stage-receipt.json`；完整命令、源码操作和退出码实时保存在 `logs/actions.jsonl` 与同目录命令日志。

产品 build `/mnt/nvme/LLM/0925/build/request-observability-20261016` 未执行新的 CMake/make，磁盘动态库仍为原 P0 库，SHA256 `cb5e0bf05ee483f4477e46e227295f0d74ea08333586cd4d3fe621c030a2e440`。host/T0 产物不代表产品库已经重建。没有 T1、没有新库实机证据、没有性能门禁重试。

本窗口只读宿主机快照（2026-10-17 01:46:49 UTC / 09:46:49 Asia/Taipei）发现用户服务 PID `221327`、colorizer PID `221328` 正在运行，8080 有监听，GPU 0–4 在使用；与此前 09:19 快照属于不同时间事实。证据 `logs/user-mode-20261017T013751Z/20261017T014649Z-scene-host-read-only-660962.log`。没有启停、重启或向该服务发请求，也没有取得该进程的实际库映射，不能拿磁盘库哈希充当映射证据。

用户原 SSD、r8 日志与部署现场未改动；第 13 节完整直接命令保持原样。当前运行服务没有加载本批修改。缓存重复事件、L1/L2 混合账本、request ID 早期注册、raw native finish/tool 顺序、native 速度和完整合同矩阵仍未完成；旧严格性能门禁仍失败。SSE 写出测速和 reasoning/answer 分账继续取消。


## 16. 用户新授权后的构建与短实测（2026-10-17，通过本批有限范围）

用户在第 15 节失败停止之后明确重新授权“立刻马上构建并且实测”，并给出第 13 节完整原 debug 命令。本批先修正已定位的旧断言，再构建和实测，不是无变化重试原失败。历史失败证据保留。

- 实现/关联测试：`2357cfbd`；旧断言修正测试提交：`b782b26e`。用户要求的颜色没有改，产品源码没有在构建后继续修改。
- 源码/分支：仍为本方案指定目录与 `fix/pstate-accesslog-silent-20261015`；恢复时工作区干净，无新增用户改动被覆盖。
- 先完成 27 项 host/T0（8 colorizer + 18 user/native emitter + 1 request progress），全部通过。最后一项的旧 callback 别名测试不代表 native 速度正确。host/T0 不能替代后面的新库实机证明。
- 预复现判定：显示筛选、原值/顺序不变、完整日志、ready 门和原颜色都先用 host/T0 复现。真实请求只验证打包新库的生产发射链和同源 user 投影，输入短、每次输出上限 32；不做长跑或多模态 P0 重验。

历史实际构建（原样保留；后续构建统一使用 `-j30`）：

```bash
cd /mnt/nvme/LLM/0925/build/request-observability-20261016
cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
make -j36 fastllm_tools
```

- 起构建前确认没有其他构建。沿用原 Cache，`CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`；实际 CUDA 命令只含 compute_75/sm_75。
- 增量重编 6 个 fastllm 翻译单元及 pytools，`-j36`；本次可运行编译单元数量有限，后段只剩单个依赖编译，未声称存在 36 个并行编译器。没有为了增加进程数强制清理重编。
- 产品构建退出 0，`[100%] Built target fastllm_tools`，`error_count=0`。
- 日志：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/20261017T020335Z-product-build-j36-149f97.log`；收据：同目录 `product-build-receipt.json`。
- 新动态库：`/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so`。
- 新库 SHA256：`3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`。它替代本方案先前的 P0 磁盘库哈希；历史 P0 证据仍使用原哈希。
- 已核对打包 `terminal_colorizer.py`、`request_progress.py` 与源码逐字节一致。

实机与服务操作：

- 构建前及启动前均重新只读确认没有 FastLLM/colorizer、8080 空闲、GPU 0–4 空闲。没有停止任何此前用户服务。
- 随后直接执行第 13 节原命令，未改 SSD、r8 日志、GPU、端口或容量；直接命令完整副本在 `logs/user-mode-20261017T013751Z/authorized-direct-deployment-command.txt`，不是包装启动脚本。原始 r8 日志只追加，历史内容保留。
- 新 server PID `310801`、debug colorizer PID `310802`；2026-10-17 02:07:40 UTC / 10:07:40 Asia/Taipei ready。实际 KV 池仍为 `818688` token；没有添加 8192 限制。
- `/proc/310801/maps` 已取得，映射到本次 build 指定库，并校验映射 inode 与新库一致；结合新库 SHA256，属于真实进程加载证明，未用磁盘哈希替代映射证据。
- 用户要求的原命令是 debug，保持 debug。user 的实测为同一份新库真实 raw 的精简投影检查，没有另起 `FASTLLM_OBSERVABILITY_MODE=user` GPU 服务，不能写成三模式独立 GPU 全矩阵通过。
- 本批结束保留该授权部署运行，没有测试后停止它。服务状态仍以最新现场收据为时间快照。

实机输入在请求前已记录大小、mtime、SHA256、UTF-8 JSON 解析方式和使用范围：

`/mnt/nvme/LLM/0925/测试/p0-inputs-20261017/text-MISS.json`，4789 字节，mtime_ns `1792191690779109698`，SHA256 `7b3ac8a2635a0213ef9072cb4c087045c195cbc1708dda1ee697073e185ad186`。请求 1 使用原 JSON；请求 2 只把 `stream` 设为 true，全部消息内容不变。生成请求清单及哈希见 `authorized-live-plan.json`。没有临时生成其他提示词，没有使用旧 supervisor、重新 seed 或更换用户 SSD。

| 请求 | 真实结果 | API input / cached / missed | API output |
| --- | --- | --- | --- |
| `fastllm-Qwen3.8-27B-FP8-311ca04e9873443482c2b335ed9bebc3` | HTTP 200，普通响应，length 完成 | 1036 / 0 / 1036 | 32 |
| `fastllm-Qwen3.8-27B-FP8-794a7d376e2e4200b78b66e1424af9fc` | HTTP 200，SSE 正常 DONE，length 完成 | 1036 / 0 / 1036 | 32 |

两次均实际 MISS，native prefill 均为 1036。没有把重复输入猜成 L1 命中，没有追加请求去强行补齐 L1 验收。完整响应及逐请求退出状态见 `live-short-results.json` 与 `live-request-*-result.json`。

user 投影的真实字段与来源：

- native：`cache_candidates` 的 L1/L2/combined 数及 l2_query_status；`cache_result` 的 source_tier/promoted_to/source_tokens/effective_reused_tokens/lookup_ms/reason；`prefill` 的 tokens。
- Python API：request_received/path、first_token/ttft_ms、request_finished 的 status/output_tokens/cached_input_tokens/effective_reused_tokens/missed_input_tokens/elapsed_ms。
- 本次未产生 Vision、SSD 恢复或 tool_call，相关选择器只有 host/T0 证据，不扩展宣称本次 GPU 已验证。
- `decode_tokens_s`、callback/output_tokens_s 和请求全程平均没有投影为 native；本批仍没有修复 native 速度计数/计时，也没有新的可靠 native decode 速度显示。
- 到达顺序保持原样；本次 raw 的部分 cache 事件先于 Python request_received，属于已知注册/生命周期时序缺口，没有在 user 中重排伪装解决。

本批投影判据全部通过：新追加 server/raw 逐字节一致、无 ANSI；off/user/debug 对同一份输入均保留完整原始纯文本日志；ready 前含 ready 行完全透传；user 保留的每个标量均来自同一个原事件，既不合计也不补数字；每个 API 完成只在 user 显示一次；DFlash/scheduler/混合速度留在完整 raw/debug。调色板与着色函数没改，真实 user/debug 回放共用打包后的同一函数。

完整证据目录：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z`。

- 27 项 host/T0：`20261017T020259Z-host-colorizer-corrected-137d56.log`、`20261017T020259Z-host-user-t0-authorized-e6b6e1.log`、`20261017T020259Z-host-python-progress-authorized-859c66.log`。
- 计划/数据：`authorized-live-plan.json`；实际请求：`live-short-results.json`。
- 本次原始切片：`new-deployment-server-slice.log`、`new-deployment-raw-slice.log`；完整历史仍保存在原 r8 两个路径。
- 终端证据：`user-terminal.capture.txt`、`user-terminal.plain.txt`、`debug-terminal.capture.txt`；capture 是终端副本，原 server/raw 无 ANSI。
- 实机/投影 verdict：`live-user-projection-verdict.json`，`passed=true`，明确有限范围与未验证项；实际加载映射也在该收据。
- 所有命令、输入来源、退出码和服务行动实时记录在 `logs/actions.jsonl`；未覆盖历史失败或停机记录。

本批满足“现在构建并做真实短请求及 user 同源显示验证”，不等于请求观测全部完成。native 速度、缓存重复/混合账本、早期请求 ID 与 raw native finish/tool 顺序、L1/L2/L3 全压力矩阵仍待办。旧严格性能门禁约 +0.734% 仍失败，不能宣称零性能回退；未重跑或放宽该门禁。SSE 写出测速、reasoning/answer 分账仍取消。


## 17. 原生 user 服务真实启动与终端实测（2026-10-17，通过本批范围）

第 16 节之后，用户明确要求“立刻马上启动 user 模式服务实测”。该新授权包含在原 GPU/8080 现场由此前 debug 服务切换到 user；本节是最新运行状态，第 16 节“尚未独立启动 user”只保留为当时的历史事实。

- 没有产品源码变化，没有重复构建；继续使用第 16 节实际构建的新库，SHA256 `3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`。产品实现 `2357cfbd`、测试修正 `b782b26e` 不变。
- 提前复现判定：已有 27 项 host/T0 与真实 debug raw 投影已覆盖筛选、字段/顺序、颜色和完整日志；原生进程的 user 环境及真正 user 终端不能由回放替代，因此执行一次实际切换和两个短请求。未重验多模态 P0、未跑长上下文或旧性能路径。
- 先核对旧 debug `310801` / `310802`、8080 与 GPU 现场，再只向确认的 server `310801` 发送 SIGTERM。看到 `pending writes saved`、`SSD prefix cache drain complete`、`Finished server process`，colorizer 随 EOF 退出，未强杀。旧管线实际退出 143（本次主动 SIGTERM 的预期状态），不是推理测试失败；证据 `native-user-live/debug-stop-receipt.json`、`debug-pipeline-exit-status.json`。
- 完整启动命令只在第 13 节原命令上改变两处：`FASTLLM_OBSERVABILITY_MODE=user`、colorizer `--mode user`。完整直接命令文件 `/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/native-user-live/complete-direct-user-command.txt`；反向替换这两处后与原命令逐字节一致，不是包装启动脚本。
- 保留 GPU 0–4、8080、原 SSD、原 r8 server/raw 路径和所有容量参数，实际自动标定 KV 池仍为 `818688` token。原日志继续追加，启动前偏移实时记在 `launch-log-boundaries.json`，包含此前 debug 和关闭记录的历史未覆盖。
- 新原生 user server PID `319645`、user colorizer PID `319646`；2026-10-17 02:19:43 UTC / 10:19:43 Asia/Taipei ready。两个进程的实际环境均为 user，colorizer 参数也确认为 user。server 的 maps/inode 与已构建新库逐项核对，证据 `native-user-loaded-processes.json`。

输入仍只从第 16 节同一 `/测试/p0-inputs-20261017/text-MISS.json` 读取；本次请求前重新记录 4789 字节、mtime_ns `1792191690779109698`、SHA256 `7b3ac8a2635a0213ef9072cb4c087045c195cbc1708dda1ee697073e185ad186`、UTF-8 JSON、全部 messages 范围及生成清单。只改变第二请求的 stream=true；每次最多 32 个输出 token。

| 请求 ID | 请求类型 | 结果 | input / cached / missed | output / finish |
| --- | --- | --- | --- | --- |
| `fastllm-Qwen3.8-27B-FP8-8f05b7ea573842e288071b4bd0f12f9a` | 普通响应 | HTTP 200 | 1036 / 0 / 1036 | 32 / length |
| `fastllm-Qwen3.8-27B-FP8-e9e8b1b921ed424180e3d966e1582f25` | stream=true | HTTP 200 | 1036 / 0 / 1036 | 32 / length |

本次是实际 native user 环境下的 GPU 请求，覆盖普通响应与流式 DONE。两次均真实 MISS，native prefill=1036；未把重复输入猜成 L1 命中。实际字段来源仍按第 16 节：native cache/prefill，Python API lifecycle/TTFT/output/status/elapsed；没有将 callback 或请求均速冒充 native decode。

实际终端证据不是事后回放：启动与运行中的工具 PTY 输出分四段读取后立即落盘为 `tty-000.capture.txt` 到 `tty-003.capture.txt`，保留 ANSI 与 CRLF。合并后的 `actual-user-terminal.capture.txt` 仅在验证比较时把 CRLF 归一为 LF，与对同一份完整 raw 按打包 user 投影得到的结果逐字一致。

- 新追加 server/raw 逐字节一致、无 ANSI；user 原生环境中的 `cache_lookup`、`progress` 等诊断仍保留在 raw，未在产生端删掉。
- ready 前 3443 行含 ready 行完全透传且无颜色；ready 后实际 user 终端为 12 行核心事件，未展示 raw 内部 progress/cache_lookup 或不可靠速率。
- 每个投影标量来自同一原事件；没有合计、换算、补数或重排；每个请求只显示一次 API request_finished。
- 现有颜色不变；实际终端 ANSI 与原函数输出完全一致，raw/server 无 ANSI。
- 原生 user 进程环境、真实新库加载映射、HTTP 状态/usage、实际终端捕获全部成立，`actual-native-user-verdict.json` 的 `passed=true`。

完整本批证据目录：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/native-user-live`。核心文件为 `authorized-live-plan.json`、`native-user-ready.json`、`native-user-loaded-processes.json`、`live-short-results.json`、`native-user-raw-slice.log`、`native-user-server-slice.log`、`actual-user-terminal.capture.txt`、`actual-user-terminal.plain.txt`、`actual-native-user-verdict.json`、完整直接 user 命令。每次操作仍先记 actions，退出码和主动 SIGTERM 原始记录保留。

阶段结束保留 user server `319645` / colorizer `319646` 在 8080 运行，没有切回 debug。本批实测补齐“独立原生 user 环境没有启动”的缺口；native 速度计数/计时修复、L1/L2/L3 压力与多模态完整矩阵、早期 request ID 与 raw finish/tool 顺序仍未完成，不能宣称全部合同或零性能回退通过。旧严格性能失败不重试、不放宽；取消功能不恢复。


## 18. 用户可读性纠正与原生速度草稿停止点（2026-10-17，未完成）

用户在查看真实输出后指出，第 15–17 节实现仍暴露 `[fastllm-event]`、source/category/event、长 ID、候选诊断与 snake_case 字段，普通用户无法阅读。此前“投影验证通过”只证明选择/日志/颜色/原生 user 启动机制正确，不代表人类可读性已满足。当前用户要求已经明确：user 的数值仍全部来自同一套 debug/raw，但终端必须是人类友好的简短英文提示，保留原颜色；不能继续直接展示结构化调试行。

用户指定核心内容为 L1/L2/SSD 实际命中 token、未命中 token、prefill/native tokens/s、SSD 读取 MiB/s 与恢复 tokens/s，以及独立的图片/视频缓存 HIT/MISS 和真实处理/恢复耗时。只显示实际记录的来源和数值，缺失值省略或 unknown；不能根据缺失事件补 0、合计、猜数或重新 tokenize。多模态与 Prefix 分开；候选查询、原始字段名、source/category/event 留在 raw/debug。完整公开 ID 可在开始显示一次，后续并发区分只用显示短编号，不把编号当成新指标。

原生速度与必要显示作为同一批次规划。自审再次确认：native 计数仍在部分 prefill、EOS/stop/输出上限过滤之前；Python 按 callback 计数，`llm.py:3150` 附近 5 秒空 heartbeat 会被 `reporter.output(1)` 误记为首 token。用户给出的请求 `fastllm-Qwen3.8-27B-FP8-fbb25a6396254110b78c1825647dbc25` 中 Python first_token 先于实际 SSD 恢复和 Vision 处理，不能作为可靠 native 首 token。该问题尚未修复。

本批试图写入源代码时，定位保护断言在 `int chunkedPrefillToken = -1` 必须唯一的检查上失败，立即停止，无重试、无构建、无测试、无服务启停。失败不是推理或编译结果；是源码编辑保护中止，不能记成新功能完成。原始日志 `logs/user-mode-20261017T013751Z/20261017T024541Z-implement-native-generation-metrics-b736d2.log`，完整脚本实时保存在 actions 的 action_stdin，收据 `core-display-native-edit-failure.json`。

- 未完成草稿 checkpoint：`965e48ea`，只增加 `include/utils/native_generation_metrics.h` 与 `basellm.h` 内状态/函数声明，未接入 cpp 或任何执行路径，未验证，不能部署。
- 人类友好 formatter 尚未实现；原生速度尚未接入或验收。当前停止于此，不把头文件草稿说成实现。
- 当前磁盘/运行库仍为上一已构建库 `3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`。本批没有将草稿构建或复制到用户服务。
- 本批只读现场看到用户另行启动的 server `330941` / user colorizer `330942`（8080，原 SSD/r8 日志）；此前本代理 `319645` 只是历史快照，不能继续写成当前 PID。本批没有操作任何服务。
- 接续必须先检查 Git、定位当前函数内的精确修改边界，按用户新授权恢复；避免再次用不唯一的全文件文本锚点。先完整自审再一次性实现 user 可读显示、原生真实提交计数/计时和 callback 来源区分，host/T0 先行，不重复 P0 或旧性能失败路径。

SSE 写出测速与 reasoning/answer 分账仍取消，原 SSD/GPU/容量/日志和颜色规则保留。当前 user 的人类可读显示与 native 速度仍未完成。


## 19. 人类可读 user 核心显示与原生计量完成（2026-10-17，通过本批范围）

用户要求立即修复“把 debug 结构化行直接显示给用户”的问题，并明确要求 L1/L2/SSD 命中 token、未命中 token、prefill/native tokens/s、SSD 速度和多模态图片数据均来自同一套 debug/raw 原始数据，终端使用用户友好文案。该批实现和验收已完成。

源码与测试：

- 核心实现/测试：`a43dd401`（native committed-token 计数、单调窗口、Python callback 来源区分、人类可读投影及测试）。
- 显示去重：`e7e4d89d`（仅 user 终端去除同一请求重复 cache_result，raw/debug 保持两条原始事实）。
- 先前不完整头文件草稿：`965e48ea` 已被核心实现接入；不可把它单独当成完成状态。
- 文档 checkpoint 以本节完成提交为准。

### 实现口径

- native 计数在 EOS/stop/partial-prefill 过滤后、token 实际进入 `resultTokenQueue`、`allTokens` 并递增 `curTokens` 后记录；DFlash/MTP 未接受草稿不计入。
- prefill 和生成阶段使用 monotonic clock；生成速度窗口从 prefill 完成后开始，Vision encode 时间单独记录并从 native prefill elapsed 中排除。
- raw/debug 保留 `native_generation_summary`、`native_decode`、`prefill_speed`、`vision_*`、Python callback 和 request average 的完整字段。Python 空 heartbeat 不再触发首 token；Python 字段明确为 callback/total average，不能冒充 native。
- user 只输出人类可读提示，数值直接复制对应 raw 事件：`L1 cache: hit N tokens`、`L2 cache: hit N tokens`、`SSD cache: hit N tokens`、`Uncached: N tokens`、`SSD read: N MiB/s | restore: N tokens/s`、`Prefill: N tokens | N tokens/s`、`Native decode: N tokens/s`、`Image/Video cache: HIT|MISS`、`Image/Video processing: N ms`、`Finished: status | output tokens | elapsed`。可靠数据缺失时显示 `unknown` 或省略，不补 0。
- user 去掉 `[fastllm-event]`、source/category/event、native handle、调试 ticket、候选页和内部 scheduler 字段；完整 raw/server 仍纯文本、无 ANSI。ready 前加载日志仍原样透传。现有 palette、颜色函数未改。
- 多请求用短的终端编号；公开 request ID 只在开始显示一次。Prefix 与 Vision 分开；相同 cache_result 只在 user 终端去重，raw/debug 不去重。

### 构建

固定目录 `/mnt/nvme/LLM/0925/build/request-observability-20261016`，显式 SM75，命令 `make -j36 fastllm_tools`；CMake Cache 保持 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`。本次完整依赖重编观察到 62 个编译/驱动进程，构建退出 0，`[100%] Built target fastllm_tools`，`error_count=0`。

- 构建日志：`/mnt/nvme/LLM/0925/logs/user-mode-20261017T013751Z/20261017T030759Z-build-native-readable-j36-f0584b.log`。
- 动态库：`/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so`。
- SHA256：`8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`。
- Python 打包文件与源码逐字节一致；最后一次显示去重是 Python-only 增量构建，native 库哈希不变。

### Host/T0 证据

- 人类可读投影：19 项（含真实 native emitter T0；无 skip）通过。
- colorizer：8 项通过。
- Python callback/heartbeat/provenance：5 项通过。
- production native metrics T0：1 项通过，实际使用生产 helper；验证 committed queue 计数、prefill 过滤、Vision 排除、单调窗口、unknown 边界和真实 hook 位置。
- 总 host/T0 证据日志：`logs/user-mode-20261017T013751Z/20261017T030711Z-host-human-readable-final-a9a5ae.log`、`.../20261017T030711Z-host-colorizer-final-3201a6.log`、`.../20261017T030711Z-host-progress-final-d7bbc7.log`、`.../20261017T030711Z-host-native-t0-final-8484be.log`。

### 隔离 GPU 实测

为避免干扰用户现场，先用 GPU5–9、18080、独立 `SSD/user-readable-native-20261017T0310`、8192-token 压缩池完成一次短验收；用户 GPU0–4/8080 服务未被操作。5 个请求均 HTTP 200：1-token 边界、普通 32、流式 32、图片冷、图片重复。五个 raw/server 完整相同且无 ANSI；native summary 的 `generated_tokens` 与 API completion 一致；图片分别 MISS/HIT，Vision 排除时间真实记录；1-token native rate 是 unknown。隔离完整证据：`logs/user-mode-20261017T013751Z/core-readable-live`，verdict `core-live-verdict.json`。

本隔离批没有新 SSD L3 restore；因此没有伪造 SSD 速度或 0。SSD 命中/读取速度的人类可读映射已用 host 真实事件及此前用户 raw 实测字段验证；完整 L3 新库 GPU restore 仍不是本批新增验收项。

### 原配置最终 user 实测

隔离通过后，按第 13 节原命令只使用 `FASTLLM_OBSERVABILITY_MODE=user` 与 `--mode user`，恢复 GPU0–4、8080、原 SSD、r8 日志和完整容量。此前 PID `330941` 已在接手现场前消失，原因未知；本代理没有停止它。随后新启动 PID `372864` / colorizer `372865`，实际 maps/inode 指向本次新库，ready 时池为 `818688` token。服务在最终验证后保留运行。

最终请求输入仍从已记录的固定 `/mnt/nvme/LLM/0925/测试/p0-inputs-20261017/text-A.json` 与 `append-image-1.json` 派生，未改消息内容；请求上限 32。两请求均 HTTP 200、length、输出 32 token：

| 请求 | API input / cached / missed | 实际 user 核心显示 | native summary |
| --- | --- | --- | --- |
| text-native | 3084 / 0 / 3084 | `Uncached: 3084 tokens`; `Prefill: 3084 tokens | 1473.180 tokens/s`; `Native decode: 51.291 tokens/s` | generated 32 = prefill 1 + decode 31 |
| image-cold | 4621 / 3072 / 1549 | `L1 cache: hit 3072 tokens`; `Image cache: MISS`; `Image processing: 3039.505 ms`; `Uncached: 1549 tokens`; `Prefill: 1549 tokens | 1359.798 tokens/s`; `Native decode: 27.962 tokens/s` | generated 32 = prefill 1 + decode 31; vision excluded 3039.505 ms |

最终真实终端捕获与同一份 raw 按打包 colorizer 的 user 投影逐字一致；实际 plain 终端证据 `core-readable-live/original-user-deployment/actual-human-inference.plain.txt`，原始捕获 `actual-terminal.capture.txt`，raw slice `raw-slice.log`。完整最终 verdict：`core-readable-live/original-user-deployment/final-verdict.json`。用户部署完整直接命令：`core-readable-live/original-user-deployment/complete-direct-user-command.txt`。

最终 user 终端示例：

```text
[1] L1 cache: hit 3072 tokens
[2] Image cache: MISS
[2] Image processing: 3039.505 ms
[2] Uncached: 1549 tokens
[2] Prefill: 1549 tokens | 1359.798 tokens/s | 1139.140 ms
[2] Native decode: 27.962 tokens/s
[2] Finished: ok | 32 output tokens | 5352.7 ms
```

### 范围边界

本批完成“同一 debug/raw 数据源 + 用户友好核心显示 + 原生 committed token/单调速度计量”的实现和验收。仍未完成：L2 busy/混合来源完整压力矩阵、缓存底层重复/ledger 全部收尾、早期 request ID 注册顺序、工具与 raw native finish 全合同矩阵、历史严格性能门禁（约 +0.734% 失败）。本批未重试或放宽性能门禁，没有宣称零回退。SSE 写出测速和 reasoning/answer 分账继续取消。


## 20. native 窗口边界复核（2026-10-17）

最终原配置 user 实测后复核了首个已提交 token 的归类：该 token 是真实 committed output，总数必须计入 `generated_tokens`；它在 prefill forward 的最后一步产生，因此记录为 `prefill_generated_tokens=1`，后续 `31` 个进入 `post_prefill_native_generation` 窗口。native tokens/s 的分子只使用该单调窗口内的 `native_decode_tokens=31`，不会把 prefill 时间或 Vision 时间除入，也不会把这 31 个重复加入总数。

两条最终请求均满足：`generated_tokens=32 = prefill_generated_tokens=1 + native_decode_tokens=31 = API completion_tokens`；文本 native `51.291 tokens/s`，图片 native `27.962 tokens/s`。这不是漏计；把首 token再加进 post-prefill 分子会错误夸大速度。复核收据：`logs/user-mode-20261017T013751Z/core-readable-live/original-user-deployment/native-window-final-audit.json`。没有因此修改源码、库或正在运行的服务。

## 21. 严格 debug/raw 子集最终复核（2026-10-17）

当前实现 `2727f5df` 恢复已有 native `cache_candidates` 与 `cache_restore_begin` 的 user 投影，让真实 L1/L2 零值和 SSD 恢复顺序可见；`3028a522` 移除 user 独立请求计数器，直接使用原始 request ID 后缀。本次接续复核未再改变产品源码、缓存语义或颜色。测试 `21e47dc3`、`ccd93f58` 约束事件/字段来自真实 producer；`ee2077c9` 增加禁止独立计量/数值计算的检查；`f615f3eb` 保存 active AGENTS 维护规则。

- host/T0：用户投影 28 项（含 native emitter T0）、颜色 8 项；native T0 在单独启用 probe 后通过。user 不使用独立计数器、计时器、缓存查询、重新 tokenize、数值运算或补数；白名单事件和字段均能在 native/Python raw producer 中找到。
- 当前 build 内 `terminal_colorizer.py` 与源码逐字节一致，SHA256 `5ab6fe7aca3b29b82ace9527f66b7960e6fb06878ca550ec54ef0e6894126ab7`；动态库 SHA256 `8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`。
- 当前原配置 user 进程为 server `419532`、colorizer `419533`，8080、GPU0–4、原 SSD `/mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016`、r8 server/raw 日志和 818688-token 容量保留。
- `/mnt/nvme/LLM/0925/测试/user-readable-20261017T0310/text-native.json` 已记录大小、mtime、SHA256 和全量 JSON 解析范围；两次普通 HTTP 请求均 200、32 output tokens。首请求 raw 为 L1=0、L2=0 → L3 SSD→L1，显示真实 SSD `363.728 MiB/s`、恢复 `3322.705 tokens/s`；第二请求 raw 为 L1 3072。两次 native `generated_tokens=32=1 prefill + 31 post-prefill decode`，user 显示的 native decode 速度分别为 `38.547`、`40.194 tokens/s`。
- 实际 PTY user 输出去除了结构化 debug 字段；按完整 raw（含 ready 行）回放与实际 PTY 逐字一致。server/raw 逐字一致、无 ANSI；debug 回放无损保留同一原始事件顺序。
- 原始失败验证器因从 ready 后切片回放而未恢复 ready 状态，已保留失败日志并用完整原始 ready 上下文修正；没有重发请求，也没有改变服务现场。

证据目录：`/mnt/nvme/LLM/0925/logs/user-strict-subset-final-20261017T0421`；完整 verdict 为 `strict-subset-live-verdict.json`。这次复核不扩展 L2 混合/压力矩阵、Vision 新实测或旧严格性能门禁；约 +0.734% 性能失败仍未重试。

本批完整证据与限制：

- 固定 build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`。最近 native 完整构建为第19节 `20261017T030759Z-build-native-readable-j36-f0584b.log`；最新 Python 打包增量为 `logs/user-mode-20261017T013751Z/20261017T041159Z-rebuild-strict-debug-subset-package-1087d7.log`。沿用 Cache，显式 `CMAKE_CUDA_ARCHITECTURES=75`，`make -j36 fastllm_tools` 成功，error 数为0。此后只有测试/文档变化，不重复构建。
- 当前新增 host/T0 证据：`logs/user-mode-20261017T013751Z/20261017T042259Z-test-current-strict-subset-66f723.log`（27投影+8颜色通过，native一项初次缺probe跳过），`20261017T042337Z-complete-native-subset-t0-d2d427.log`（补启实际native emitter的一项通过）。总计36项通过，无待执行项。此前 native metrics host/T0、GPU压缩短跑和Vision实测在第19节，未无变化重复。
- 输入 `/测试/user-readable-20261017T0310/text-native.json`，14133字节，mtime_ns `1792206587516171890`，SHA256 `677413ed373fb85899b6e3f7359fce4183b24a239fb161ba7c1461dee1a99292`；UTF-8 JSON整份body保持不变，两个32-token短请求。manifest、原响应、请求前后记录都在本节证据目录/actions。
- 实际字段来源：L1/L2候选与查询状态来自native `cache_candidates`；SSD读取开始来自native `cache_restore_begin`；实际来源/提升目标/复用数与速度来自native `cache_result`；未命中、prefill速度来自native `prefill_summary`/`prefill_speed`；首token和native速度来自native `native_first_token`/`native_decode`；生成计数核验来自native `native_generation_summary`；开始/工具/最终状态与API输出数来自Python原事件。Vision类型/命中/耗时来自native `vision_*`，当前两请求没有Vision，不补数或宣称新Vision覆盖。
- Python callback与请求总平均保持debug诊断，user不把它们当native；当前native窗口明确为post-prefill，32总输出=1 prefill生成+31 decode生成。
- 当前服务 maps/inode 与库路径核对见 `current-service.json`；不能把单独磁盘SHA当历史进程映射。此前在04:15 UTC以原直接user命令重启到419532/419533；本次接续没有启停服务，发送两短请求后保留原服务运行，r8日志只追加，原SSD保持。
- 严格子集维护规则已在 `/mnt/nvme/LLM/0925/fastllm/AGENTS.md` 与active checkout的AGENTS中落盘。前一仓库大量原有修改/已暂存修改全部保留，本次不混合提交；active规则已提交 `f615f3eb`。
- 当前仍有首请求native候选可能早于Python request_received的注册/生命周期时序缺口；user保留真实顺序，不在显示端重排。L2混合/压力、完整缓存账本/工具生命周期矩阵和历史严格性能门禁未完成；不宣称全任务完成或零性能回退。SSE测速和reasoning/answer分账保持取消。
- 完整直接user部署命令：`/mnt/nvme/LLM/0925/logs/user-strict-subset-final-20261017T0421/complete-direct-user-command.txt`。它是第13节原命令仅将两处mode改user，GPU/8080/原SSD/原r8日志/容量原样保留，不是包装脚本。
- 失败原始记录：接手核验曾使用不存在的源码路径 `tools/ftllm/terminal_colorizer.py` 而停止，实际路径为 `tools/fastllm_pytools/terminal_colorizer.py`；初次终端比较遗漏ready上下文；旧文案精确替换保护断言停止。均保留actions/原日志，修正各自验证或文档入口后完成，未重发请求、未改验收阈值。

## 22. 完整问题账与本次真实长上下文缺口（2026-10-17，尚未修复本批新问题）

用户纠正：第21节的user严格子集验收只证明已选事件的来源、值、颜色和日志保全；不能证明整个缓存生命周期、长多模态续聊或SSD后台落盘正确。此前只列9项不完整。以下逐项记录当前对话、源码和交接已暴露的问题；“已修”限列明范围，“待核查”不能冒充已确认根因。历史章节和失败证据继续保留。

### 22.1 已暴露问题逐项账本

| ID | 问题 | 当前状态／证据边界 |
| --- | --- | --- |
| B01 | 追加图片使前置文本L1错误退到SSD | 22611e85已修并完成原受控验收；不是B02已修的证明 |
| B02 | 上轮已完成的后段prefill，下轮仍重复计算，前缀复用长期停在39936 | 当前P0优先项，尚未修复；本节两真实请求已证明现象，尚需压缩复现和定位 |
| B03 | user隐藏L1/L2零值与SSD之前的候选查询结果 | 2727f5df已投影已有native事件；不代表底层命中全面正确 |
| B04 | 同一次cache_result重复显示／重复底层事件 | user终端已去重；raw底层Prepare/Restored重复事件仍待收尾，不能累加 |
| B05 | 总输入、已复用与待预填的数量和时间点显示不清 | 108333/39936/68397在native summary已有真实字段；user缺少及时说明，待改 |
| B06 | native计数在实际提交之前，混入草稿、EOS/stop或partial-prefill占位 | a43dd401接入committed queue之后计数，已有host/T0和短GPU证据 |
| B07 | native生成计时混入prefill等非生成阶段 | a43dd401按post-prefill单调窗口分离；仍需保持真实边界 |
| B08 | Python callback／全请求平均被别名为native decode | a43dd401分源；user不采纳callback或总平均冒充native |
| B09 | 空heartbeat触发虚假的首token／TTFT | a43dd401已修，已有对应测试 |
| B10 | 长多模态prefill执行中没有真实进度，结束后才显示速度和未命中数 | 尚未修复；底层内部分块执行时没有同源prefill进度事件；必须debug/raw先实现再投影 |
| B11 | user按每秒输出native累计速度，形成多行刷屏，显示策略未收敛 | 当前行为真实但显示缺口未收尾；用户询问DFlash口径不代表授权取消实时速度，不能擅自改为只显示最终值 |
| B12 | SSD后台同步落盘的排队、开始、提交和失败不可见 | 尚未完成；已有部分文本被PrefixCacheDebug开关控制，FASTLLM_OBSERVABILITY_MODE=debug不等于prefix_cache_log_level=debug；需真实共享raw事件 |
| B13 | user直接暴露结构化debug字段，普通用户无法阅读 | a43dd401主体已改为简短英文，但B05/B11/B12/B14等可读性缺口仍存在 |
| B14 | 图片未明确区分，恢复/HIT/processing分多行，无法判断是否重新编码 | 尚未修复清楚；需要原生事件明确图片标识、命中来源、是否执行编码与各耗时，user只做友好投影 |
| B15 | Vision HOST embedding缓存被描述成L1(GPU/RAM)，真实层级不清 | user已不声称GPU驻留，raw旧标签仍待纠正；Vision缓存与Prefix KV严格分开 |
| B16 | user曾有独立请求编号计数器 | 3028a522已移除，改取raw公开ID后缀 |
| B17 | user白名单含producer不提供字段，或缺失Vision类型时猜Image/Video | 当前白名单按producer/schema约束；缺失类型为Vision/unknown；字段缺失不补0 |
| B18 | user在native产生端提前过滤原始事件，raw不完整 | 已改为user/debug产生相同完整原始流；production emitter T0已验证现有范围 |
| B19 | 加载阶段原样透传与ready后投影边界缺口 | 当前host/实际PTY验证通过；颜色不改，raw/server无ANSI |
| B20 | 早期native事件公开request ID注册时序不完整 | 仍待收尾；部分cache_lookup早于Python received并缺公开ID，user禁止重排伪装修复 |

以下是既有合同中的待核查／未验收缺口，不以假设冒充已确认根因：

| ID | 待核查项目 | 边界 |
| --- | --- | --- |
| R01 | L1前段+L2后段的混合来源账本在Restored路径被覆盖 | 保留真实来源，禁止同token重复记入L1和L2 |
| R02 | L2 busy/disabled/incomplete与duplicate/gap传播 | busy不能伪装0或MISS，需完整压力矩阵 |
| R03 | SSD lookup/read/restore/promote完整窗口与速度来源 | 已有read_mib_s/restore_tokens_s不等于所有阶段耗时合同完成 |
| R04 | tool_call与native/API完成事件顺序的完整生命周期矩阵 | native生成结束不等于API请求完成；不能仅终端遮盖顺序问题 |
| R05 | 所有raw事件的seq、单调/UTC时间、source、public ID、native handle完整性 | 当前部分事件通过不代表全生产者元数据全部完成 |
| P01 | 旧严格HTTP耗时门禁约+0.734%失败 | 仍失败，不能宣称零性能回退，不原样重试或放宽阈值 |

SSE写出测速和reasoning/answer token分账已取消，不列为待实现或待用户拍板。用户反复追问构建/实测暴露的是此前验收覆盖不足，不以旧测试通过替代新问题验收。

### 22.2 两次真实请求证据与目前可确认的结论

原始日志保持 `/mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log` 和同名server日志。独立证据目录 `/mnt/nvme/LLM/0925/logs/native-prefill-progress-20261017-c8vrt886`；按request ID流式摘录，未重发长请求。

| 原请求ID末尾 | 输入 | 实际Prefix复用 | 未命中／prefill | Vision | 请求输出与耗时 |
| --- | ---: | ---: | ---: | --- | --- |
| 971e6a28974d48e1a167c7b4ab8865b0 | 108333 | L3→L1 39936 | 68397；1174.264 tokens/s，58246.689ms | 两项MISS，2931.860ms/282.271ms | EOS950；86916.2ms |
| d31882dc020a465bbfa55c403e8d73a6 | 109306 | L1 39936，L2=0 | 69370；1182.370 tokens/s，58670.292ms | 两项HIT，47.384ms/1.843ms | EOS549；67524.3ms |

因此问题不是把39936改写成100K，而是查明已完成的后段计算为何没有形成下次可复用的前缀。Vision HIT仅表示embedding复用，不证明对应Prefix KV被缓存。首请求SSD速度225.326MiB/s，restore3825.517tokens/s、restore_ms4322.657；最终native generated950=1prefill生成+949post-prefill decode，最终累计速度64.019tokens/s。native速度包含DFlash最终接受并提交的输出，不包含未接受草稿，也不是acceptance rate。

源码自审强线索（未完成host/GPU验证，不能先当作根因已验收）：多模态内部分块从恢复长度39936开始，每步2048；TryRecordPagedPrefixCacheExtra却以绝对currentLen%2048==0过滤。39936%2048=1024，该偏移在每个完整chunk后不变，可能使后续全部checkpoint被拒；预填尾部与decode记录也有额外安全门。需从生产代码抽取T0验证，再确定不改变模型chunk形状、不额外forward/同步/SSD读取/大块搬运的最小修复。不要粗暴删除安全门或伪造cache_result。

### 22.3 当前执行顺序与验收要求

1. P0先查本地页发布、线性/DFlash snapshot一致性、下一请求查询与SSD后台队列/提交；先host/T0及压缩复现，不重放100K、147456或256000定位。
2. 一次自审收敛可合并批次：缓存发布修复、native分块prefill真实进度、SSD后台真实状态事件及必要多模态字段；debug/raw先实现和验证，user后投影，不能在user独立修复统计。
3. 多模态user应清楚表达哪张图片/视频、缓存命中来源、复用的visual token和是否编码；没有原生标识/字段必须先补raw，不独立编号/计时/推算。decode当前是累计窗口；实时输出策略不得仅凭代理偏好取消，先保持既有事实源。
4. 已读源码和真实日志后才实现，合并必要的host/T0/压缩GPU控制变量一次验收。必须覆盖恢复前缀不是chunk倍数、同图片续聊后段增长、换图拒绝、DFlash状态与计数、缓存入队/提交/失败和prefill过程先于first-token。旧P0无变化通过不能替代这些新场景。
5. 显式SM75、make-j30、同build无其他构建；用户服务现为466617/colorizer466618，不再沿用419532旧快照，8080/GPU0–4/原SSD/r8日志/818688池保持。当前尚未启停服务或修改产品/构建，GPU5–9只读快照为空闲，实机前仍需再查。
6. 阶段保存中文本地checkpoint；本节是新问题记录，不是实现/构建/验收完成声明。失败记录原样保留，禁止重复同一失败路径。

### 22.4 P0/P1严重等级

按“是否造成实际缓存正确性/大规模重复计算或数据不可恢复”分级，不把单纯显示缺口夸大为P0：

- **P0-A（已修复）B01**：追加图片导致前置文本L1错误退到SSD；修复提交 `22611e85`，原受控矩阵已通过。
- **P0-B（当前未修复）B02**：后段prefill完成后没有形成下一请求可复用前缀；真实请求证明输入108333时仅L3→L1复用39936，下一请求109306仍只L1复用39936并重新prefill 69370。该问题是当前最高优先级。
- **条件P0 B12**：SSD后台写入如果仅仅是没有user显示，属于P1；若debug/raw、writer状态或下一次恢复证实checkpoint未入队、提交失败、不可恢复，立即升级为P0。
- **条件P0 R01/R02**：L1/L2混合账本或busy/disabled状态若证实导致实际错误复用、错误恢复或数据丢失，升级为P0；在确认前保持待核查。
- **P1**：B03–B05、B10–B15、B20，以及R03–R05，当前主要是观测来源、时间窗口、可读性、事件顺序和完整验收缺口；必须修复，但不能冒充缓存正确性P0。
- **发布门禁单列**：P01约+0.734%严格耗时门禁失败；这是发布/性能阻断风险，未授权前不改称P0、不重试、不放宽阈值。

P0修复顺序固定为：先证明B02的snapshot/page发布与下一请求查询链路，再核对B12后台writer实际入队/提交和R01/R02真实账本；P1投影和文案不能掩盖或替代P0修复。

## 23. B02多模态续聊快照发布修复与验收（2026-10-17，已完成当前范围）

B02根因已定位并修复。多模态请求恢复已有前缀时，`context->cacheLen=39936`，页长仍为128；后续预填充以2048为块。原代码在 `TryRecordPagedPrefixCacheExtra()` 用 `currentLen % chunkSize` 检查绝对总长度。39936 % 2048 = 1024，因此后续每个完整2048块都被拒绝发布，后续请求只能继续命中39936。该门位于多模态快照发布路径，L1/L2/SSD共用；任何恢复前缀只要与2048网格错位，都可能暴露此门槛错误；不能把根因归为L2/SSD功能本身。

- 修复提交：`f5d11ca4`，改为检查 `(currentLen - restored_cache_len) % chunkSize`，保留 `currentLen > restored_cache_len`、输入上界、128页对齐、DFlash状态和snapshot identity检查；没有改chunk大小、额外forward、GPU同步、SSD读取、数据搬运或换图身份规则。
- 生产代码T0：`/mnt/nvme/LLM/0925/logs/native-prefill-progress-20261017-c8vrt886/20261017T060250Z-run-production-offset-checkpoint-t0-b2ff28.log`，39936恢复偏移后33个完整2048块全部接受；页/部分块/越界仍拒绝。实际snapshot finder T0 `/mnt/nvme/LLM/0925/logs/native-prefill-progress-20261017-c8vrt886/20261017T060250Z-run-snapshot-source-t0-offset-regression-106032.log`通过。
- 固定build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`，显式SM75，`make -j36 fastllm_tools`成功，error_count=0；库SHA256 `9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb`。
- R3压缩GPU实测仅用GPU5–9、18080，三个显式独立SSD根为 `SSD/offset-cache-matrix-r3-l1-only`、`SSD/offset-cache-matrix-r3-l2-enabled`、`SSD/offset-cache-native-prefill-progress-20261017-c8vrt886-matrix-r3`；未触碰用户8080、原SSD或r8日志。
  - L2 off + restore=never：3072→7168，换图3072；
  - L2 on + restore=never：3072→7168，换图3072；
  - L2 on + SSD always：3072→7168，换图3072；
  - 停止后同一SSD重启：真实 `source_tier=L3 promoted_to=L1 source_tokens=7168 effective_reused_tokens=7168`，恢复后仍7168。
- 13次HTTP请求均成功；native `generated_tokens` 与API completion一致；三组raw/server逐字一致、无ANSI；实际user终端与打包投影逐字一致。完整verdict：`logs/native-prefill-progress-20261017-c8vrt886/matrix-r3/final-offset-p0-verdict.json`。
- R2矩阵因自动默认SSD目录污染控制变量，已作废并保留 `matrix-r2/invalid-control-verdict.json`；不能把R2结果混入验收。

### 23.1 官方源码调研归因

- 官方仓库 `https://github.com/ztxz16/fastllm.git` 已通过授权代理拉取到独立目录 `/mnt/nvme/LLM/0925/fastllm-official-upstream-20261017`，分支 `research/official-master-5b65a445`，HEAD `5b65a445b8a4d3bcfe923403d61d80b120528756`。直连超时记录保留，代理只用于该独立调研clone。
- 官方版本没有当前产品的 `qwen3_5_persistent.inc` / `qwen3_5_spill.inc`适配文件；当前B02门由本地多模态扩展提交 `56fe5e6ca`引入。官方对比用于归因，不覆盖当前产品源码。

B02已从当前P0未修复项移入已完成范围；仍未完成的是L2压力/混合账本全矩阵、prefill实时进度、SSD共享raw状态事件、多模态user文案收敛、早期request ID顺序和旧+0.734%性能门禁。

### 23.2 可复查的交付收据与限制

- 原错误生产门槛的CPU复现：`logs/native-prefill-progress-20261017-c8vrt886/offset-baseline-t0.json`，冷起52个可接受边界、39936恢复后0个；修复后的生产门槛T0共576个配置/偏移边界通过，其中39936对应33个完整chunk接受，任意partial尾块、非128页对齐、超输入或没有新增chunk仍拒绝。
- 实现与测试同一逻辑提交 `f5d11ca404a66996197a04d06658d6ca3ccb7dcf`：仅共享多模态snapshot门与生产抽取回归。没有改user/raw/debug字段或颜色，user并未独立修正计数/缓存判断。
- 配置/构建收据：`logs/native-prefill-progress-20261017-c8vrt886/offset-build-receipt.json`；完整构建日志 `20261017T060410Z-build-p0-offset-fix-j36-a580e3.log`，配置日志 `20261017T060353Z-configure-p0-offset-sm75-f768cf.log`。这次是单个巨大qwen3_5.cpp的增量编译，make上限为36，观察到1个cc1plus；没有为制造并行计数无故全量重编。
- R3实际加载映射/库inode和SHA、完整启动命令与环境在每组 `loaded-library.json`；最终13个HTTP200、每个16个committed输出计数与API一致，四个真实终端文件均与打包user对同份raw投影逐字一致；最终判据 `matrix-r3/final-offset-p0-verdict.json`。native/缓存显示仍直接来自原始事件和API usage，没有修改投影。
- 前两控制组的准确口径是“L2 off/on且SSD restore=never”：正常后台写仍保留，不能称完全禁用SSD后端；每组目录在启动前为空，ready后解析原生实际生效目录和policy再发请求。未做L2压力/溢出推广归因。新后段成功提交的durable回调三组各7条；重启后原图真实L3→L1复用7168、未命中1549。
- 16384-token池仅用于隔离T1，部署命令没有这个限制。历史完整100K请求只读分析，没有由代理重发。新增输入只从测试目录既有text-A/append-image-1/append-image-2/text-MISS派生；图片后追加4份text-MISS原文，续聊追加真实assistant响应和既有user文本。大小/mtime/SHA/解析范围均在actions、输入计划和每次HTTP前记录；派生输入保存在 `/mnt/nvme/LLM/0925/测试/offset-cache-native-prefill-progress-20261017-c8vrt886-matrix-r3`。
- 未计算的尾部不是任意可以按128截断的线性/DFlash状态：本修复只发布原有forward已完成的完整chunk，不为了凑页边界切块或多跑forward；因此下轮仍可能重算不足一个2048块的旧尾部加新消息。不能把7168伪报成8717。
- 原始失败/取消全部保留：直连GitHub超时后走授权代理；官方同名适配文件不存在的读取脚本停止；一次已知包导入路径误用停止、改成测试文件直接运行；R1在加载阶段因验证脚本问题取消、无HTTP；R2因SDK隐式默认SSD污染被作废。R2默认SSD落在build/xdg-cache下违反目录规范，已停止使用，历史字节保留不删除/搬迁；只有显式隔离SSD根的R3用于最终验收。文档EOF格式检查失败已纠正，不等于产品测试失败。
- 所有隔离服务由本代理启动并已优雅停止，18080已无监听。原8080用户服务在本批期间由用户多次自行变化，代理未向其发信号或重启；最终只读快照 `matrix-r3/final-service-scene.json` 记录用户PID542341监听8080。时间快照不代替未来现场检查。
- 完整直接user部署命令：`/mnt/nvme/LLM/0925/logs/native-prefill-progress-20261017-c8vrt886/matrix-r3/complete-direct-user-command.txt`；与第13节原命令只差两处mode=user，保持GPU0–4、8080、原SSD/r8日志及容量，不带T1限制，不是包装脚本。
- B02当前范围已完成，禁止因此宣称所有请求观测或零性能回退完成。B05/B10/B11/B12/B14/B15/B20及R01–R05中未完成项仍按第22节问题账处理；旧+0.734%性能门禁不重试、不放宽，SSE/思考分账保持取消。

## 24. 用户原配置第二到第三请求命中时序观察（2026-10-17，待继续收敛）

用户在使用新库、原GPU0–4、原SSD和8080配置实测时报告：第一请求从旧SSD恢复39936并完成约70K未命中预填充；紧接着同一上下文的第二请求仍未显示新增后段命中；到第三请求才命中约109568。第一请求当前只读raw审计已确认使用库SHA256 `9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb`，输入109963、旧缓存39936、未命中70027，正常完成。用户尚未提供第二/第三请求ID和完整raw片段，因此第二到第三之间的实际cache_candidates/cache_result、后台writer队列和request时序还不能凭终端行猜测。

这条生产观察不能被R3隔离矩阵覆盖：R3在独立SSD和短输入中同一服务内续聊可立即3072→7168，SSD重启可L3→L1恢复7168；用户原配置的第一请求后续发布可能受更长快照、后台持久化完成、请求启动时机或上下文消息键变化影响。当前将B02标记为“核心绝对分块门已修复并通过隔离验收；原配置第二→第三请求发布时序仍待原始事件核对”，不能宣称用户现场完全闭环。

下一步只核对用户第二/第三请求的完整raw/debug事件：

- 第一请求完成后是否出现对应后段snapshot/queue/admission/durable事件；
- 第二请求的candidate上限、L1/L2/L3 query状态和实际cache_result来源；
- 第二请求是否在后台发布完成前开始，是否使用同一完整历史前缀；
- 第三请求命中的109568来自L1、L2还是L3，是否与前两请求的token账本一致。

不得通过等待、重复请求、user显示层合计或改缓存阈值掩盖该时序问题；必须先从debug/raw事实源确认，再决定是否需要新的原生修复。


## 25. 当前未闭环问题总数（2026-10-17，当前状态）

按独立问题计算，当前还有 **16项** 未完全闭环；B01和B02的绝对分块门已修复，不再把已修复核心根因重复计数。新增B21为SSD恢复性能P0，见第26节。

### 25.1 已确认但仍未闭环：10项

1. **B02残余生产时序**：核心快照发布门已修复，但用户原配置报告第二请求未新增命中、第三请求才命中约109568；缺第二/第三完整raw，后台发布/查询时序未定案。
2. **B04**：raw底层Prepare/Restored重复事件仍未收尾。
3. **B05**：总输入、复用、未命中数量与时间关系的user说明仍不清楚。
4. **B10**：长多模态prefill过程没有真实同源进度。
5. **B11**：native累计速度在user端多行刷屏，呈现策略未收敛。
6. **B12**：SSD后台排队、开始、提交、失败尚未进入共享debug/raw事件。
7. **B14**：多图片的编号/来源、恢复、HIT和重新编码仍不够清楚。
8. **B15**：Vision HOST/GPU真实层级文案和raw旧标签仍待纠正。
9. **B20**：早期native事件的公开request ID注册顺序仍有缺口。
10. **B21（P0性能）**：旧109568-token总恢复522.233 tokens/s；发布重复扫描修复后，用户117760-token已实测4269.352 tokens/s，但用户明确仍不够。读取206.509MiB/s/18.478s、Import9.103s、L1发布5.769s仍待优化，B21不关闭；最新现场与下一步见第27节。

B03、B06、B07、B08、B09、B13主体、B16、B17、B18、B19已在当前范围完成或受约束；B13的残余可读性归入B05/B11/B12/B14，不重复计数。

### 25.2 待核查合同项：5项

- R01：L1前段+L2后段混合来源账本；
- R02：L2 busy/disabled/incomplete、duplicate/gap传播；
- R03：SSD lookup/read/restore/promote完整窗口与速度来源；
- R04：tool_call与native/API完成生命周期顺序；
- R05：raw事件seq、单调/UTC时间、source、公开ID、native handle完整性。

### 25.3 发布门禁：1项

- P01：旧严格HTTP耗时门禁约+0.734%失败；不重试、不放宽，不能宣称零性能回退。

合计：**10 + 5 + 1 = 16项**。SSE写出测速、reasoning/answer分账保持取消，不计入未完成数量。当前完整证据和历史时态见第22–24、26节；本节是接手和汇报使用的唯一当前计数。

## 26. B21：SSD恢复性能P0（2026-10-17，最小修复进行中）

### 26.1 事实与口径

- 原请求为 `fastllm-Qwen3.8-27B-FP8-a2b4aaff55034db7809a9f656b5edd7c`，用户r8 raw日志本轮定位60017–60063行。原生结果为 `source_tokens=109568 read_mib_s=214.397 restore_ms=193207.231 restore_tokens_s=522.233`。
- 总恢复速率反推约209.8秒，193.207秒属于读取结束后的Import窗口。剩余约16.6秒还可能包含调度等待，不能冒充裸SSD顺序读取测试。缓存命中不等于性能收益，不能用旧P0通过关闭B21。
- 已核对PCIe Gen3 x4；约3.94 GB/s为编码后理论链路上限，有效带宽更低。未测裸盘持续速度，不能承诺4 GB/s，也不能把应用层214 MiB/s当SSD本体上限。
- GDS改变搬运路径，不自动免除完整性校验；先前“校验全部移到后台”或“用了GDS就无需校验”的表述不作为方案。当前完整校验、身份、原子性和旧SSD兼容性全部保留。

### 26.2 已定位根因与本批范围

`src/models/qwen3_5_spill.inc::PublishDirectPagedPrefix()`原来在发布前、发布后及失败回滚时，按每个page/layer/side/rank身份重查整段前缀。P页、M个manager的成功路径有2×M×P次查询，每次最多遍历P页，形成O(M×P²)扫描，多模态额外页键还会放大哈希和字符串复制。

本批最小修复：

- 发布前、发布后分别每manager查询一次，结果仅在本次受锁保护的阶段使用，不跨请求缓存；逐页真实GPU页、generation、producer event和lease验证保留。
- 回滚每manager查询一次，删除新页后每manager只重建一次trie hole；保留原GPU引用释放、L2租约回滚和原子CommitL1Batch。
- cleanup guard直接引用实际lambda类型，避免临时std::function转换；没有禁用编译告警。此前T0因GCC maybe-uninitialized/Werror停止，原日志 `logs/direct-publish-t0-20261017T090759Z-608af5-compile.log` 保留，未执行其断言程序。
- 新增native共享raw事件 `cache_import_profile`：pre_publication_ms、l1_publication_ms、elapsed_ms；`cache_restore_profile`：read_ms、import_ms、total_ms、verified_payload_bytes、imported。字段由原生单调窗口实测产生，user不增加独立统计或投影，颜色不改。
- 不改存储格式、对象去重、checkpoint身份、校验、GPU容量、模型forward或用户SSD。没有增加payload拷贝、SSD额外读或GPU同步；新增缓存只有页ID元数据。

### 26.3 提前复现与T0证据

重复查询和事务回滚可在CPU元数据层提前复现，因此先T0；不重放100K/147456/256000，不重试旧+0.734%门禁。真实H2D、producer event和恢复窗口须后续最小压缩GPU验证。

新增 `test/api/test_qwen35_direct_publish_t0.py` 抽取完整生产发布函数，页表/GPU是带查询计数的metadata fake，ownership ledger使用生产头文件。控制组取已提交c238b4a1的原查询算法，只把cleanup guard声明改成与candidate同样的lambda引用，查询算法不变；两组都以完整Werror编译，没有关闭告警。

- candidate：`logs/ssd-publication-fix-20261017/100049-b197d5d6.log`，退出0。
- baseline：`logs/ssd-publication-fix-20261017/100053-df183537.log`，退出0。
- CPU探针用make -j36，产物仅在固定build的host-probes/direct-publish；不加载模型、不用GPU、不读用户SSD。

| 前缀 | manager | 原查询次数 | 新查询次数 | 原页位置访问 | 新页位置访问 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 7168 token / 56页 | 8 | 896 | 16 | 25088 | 448 |
| 16384 token / 128页 | 8 | 2048 | 16 | 131072 | 1024 |
| 32768 token / 256页 | 8 | 4096 | 16 | 524288 | 2048 |

同时通过已有L1前段复用、L2→L1成功、最后一条stale lease拒绝且无部分提交、publish false/throw、rollback callback throw、缺producer event、L1/L2重复owner拒绝和host promotion refs归零。回滚最多每manager三阶段查询、一次hole重建。mock墙钟不能作为实际trie/GPU加速倍数。

当前源码和T0、产品构建、隔离GPU已完成，具体见26.5节；B21保持未闭环，读取侧214 MiB/s没有宣称已修。

### 26.4 官方成熟实现参考与后续边界

- vLLM：固定block、前缀及extra key身份、引用计数；不是“SSD hit自动零拷贝”的证明。官方：https://docs.vllm.ai/en/latest/design/prefix_caching/
- SGLang HiCache：GPU/host/storage分层、page-first/page-first-direct、异步预取、GPU-assisted传输和层间重叠；其direct I/O backend指CUDA搬运，不能误写为默认GDS。官方：https://docs.sglang.ai/docs/advanced_features/hicache_design
- LMCache：pinned host tier、异步落盘/预取与可选GDS路径；项目内部L1/L2命名不能直接套到本合同。官方：https://docs.lmcache.ai/developer_guide/architecture.html 与 https://docs.lmcache.ai/mp/l2_storage/index.html
- NVIDIA GDS/cuFile：满足硬件、文件系统、拓扑和对齐条件时支持storage到GPU DMA；compatibility仍可能经CPU内存，也可能存在GPU bounce buffer。官方：https://docs.nvidia.com/gpudirect-storage/overview-guide/index.html 与 https://docs.nvidia.com/gpudirect-storage/best-practices-guide/index.html

原始抓取在 `logs/ssd-official-research-20261017T094214Z-296d4b`、`...T094307Z-e5dffe`、`...T094335Z-57f5d6`，失败URL与stderr保留。没有安装驱动、启用GDS或切换缓存格式。

本批之后若仍慢，依据真实profile再确定物理区间合并、减少重复记录校验、预分配/批量异步H2D或可选GDS的独立范围。禁止取消校验、跳过命中、额外前缀计算或伪造速度换取表面收益。

### 26.5 本批交付、构建与短GPU证据

- 实现/测试提交：`5e4b53c6`。唯一build仍为 `/mnt/nvme/LLM/0925/build/request-observability-20261016`；没有改原SSD格式、user投影或颜色。
- 配置：`logs/ssd-publication-fix-20261017/100455-b9c7cfdc.log`；构建：同目录 `100509-38e3ae08.log`，实际make退出0、目标 `[100%] Built target fastllm_tools`、error_count=0。Cache为 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`，命令make -j36；此次增量只重编一个qwen3_5.cpp，实际观察1个cc1plus，没有强制清理全量编译。
- 动态库 `/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so`，SHA256 `a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`；完整收据 `logs/ssd-publication-fix-20261017/build-receipt.json`。
- 最终candidate T0在页ordinal前置校验后重新验证：`logs/ssd-publication-fix-20261017/100451-1062aae2.log`。历史控制组使用26.3节证据，未无变化重跑。
- Host：user投影28项，其中既有native-emitter环境项skip 1，实际执行27；颜色8、request progress 5、prefix logging 3，总计43通过、1 skip。该skip未冒充通过；本批生产发布T0和新库GPU原生事件另有真实证据。日志 `101137-bc7c4d54.log`、`101137-6860f411.log`、`101138-4cf1342f.log`、`101138-d377952f.log`。prefix logging的非法verbose参数输出是预期拒绝测试，unittest退出0。

跑前判定和现场：CPU可提前验证重复查询/回滚，只有真实KV搬运、producer event与计时字段进入压缩GPU。复用已有专用测试SSD `SSD/offset-cache-native-prefill-progress-20261017-c8vrt886-matrix-r3`，无新seed；GPU5–9、18080、16384-token池、最多16输出，完整命令和环境在 `live-100843/plan.json`。不是用户部署配置，未向8080发请求/信号或改原SSD/r8日志。

输入仅为 `/mnt/nvme/LLM/0925/测试/offset-cache-native-prefill-progress-20261017-c8vrt886-matrix-r3/image-long.json`，整份UTF-8 JSON，消息未改；大小/mtime/SHA和请求前范围均实时记在actions及plan，两个请求均复核输入来源。没有100K/147456/256000定位或旧严格性能重试。

隔离server PID59185在2026-10-17 10:10 UTC前后ready，实际maps/inode与新库SHA逐项核对，见 `live-100843/loaded-library.json`。两个请求均HTTP200、8717 input / 7168 cached / 1549 missed / 16 output，native generated与API completion一致：

| 请求 | 实际来源 | 原生阶段耗时/速度 |
| --- | --- | --- |
| d798ff49e55241ec80428ba8274d946b | L3→L1 7168 | read_ms=1256.756；import_ms=795.407；total_ms=2052.537；read_mib_s=271.302；restore_tokens_s=3492.264 |
| 556f71f740fc4275b7becbef029f721f | L1 7168 | 无cache_restore_begin，不再SSD恢复 |

第一请求真实 `cache_import_profile`：pre_publication_ms=362.828、l1_publication_ms=432.379、elapsed_ms=795.207，scope为through_l1_publication，不能把pre_publication_ms进一步编造成纯H2D/CPU分项。`cache_restore_profile`直接记录read/import/total及verified_payload_bytes=357523500。

本次snapshot元数据下仍有432.379ms花在L1发布，读取仍为271.302MiB/s，未达到裸盘上限。历史R3同7168导入约1478.8ms可作背景参考，但不是本轮配对严格性能比较；不宣称固定加速倍数、109568性能已通过、零回退或4GB/s。

原始证据目录 `logs/ssd-publication-fix-20261017/live-100843`：完整raw/server/terminal、逐请求response/result、maps、启动计划、`verdict.json`；总收据同父目录 `live-receipt.json`，passed=true。raw/server逐字一致且无ANSI，新字段全部native同源；user未独立修复/添加任何指标。

隔离服务已SIGTERM优雅停止，看到pending writes saved/drain complete/Finished server process；只停止本代理启动的PID，未操作用户8080。当前现场仍须交付前只读复核，不凭历史PID自动启停。

保留原现场的完整直接user部署命令为 `logs/ssd-publication-fix-20261017/complete-direct-user-command.txt`，与已有原命令保持一致：GPU0–4、8080、原SSD/r8日志、0.96、L2 4GiB、max_batch8、chunk2048，没有T1池限制；不是包装脚本。本批没有自动启动用户部署。

最新用户117760-token实测已在27节取得。4269.352 tokens/s仍未达标，下一步回CPU/T0或压缩T1定位读取与L1发布剩余开销，不重跑长请求或降低校验/性能标准。

### 26.6 用户授权原配置部署与同步监控（2026-10-17）

用户明确要求“部署完成后，我自己实测，同时给我部署命令，你同时监控”。本批只部署与监控，没有代理HTTP推理请求，没有重建产品库。

- 起服务前核对：Git干净、HEAD 0b430d2e；实际FastLLM进程为空、8080无监听、GPU0–4空闲。原r8 server/raw均为2345480字节，inode130449539/130449540，日志边界实时记录，没有覆盖或清理。
- 使用第13节原始直接命令，只保留最新授权的两处mode=user；GPU0–4、8080、原SSD、r8路径、0.96、L2 4GiB、chunk2048、max_batch8与原容量不变，没有kv_cache_limit/T1短跑限制，未改成服务包装脚本。
- server PID70894、user colorizer PID70895；2026-10-17 10:23:06 UTC / 18:23:06 Asia/Taipei ready。真实KV池818688 token，监听0.0.0.0:8080。
- /proc/70894/maps路径、inode131754989、磁盘新库SHA256逐项核对一致；实际user环境和GPU映射也已核对。SHA256 a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b，不以磁盘SHA冒充历史进程映射。
- 独立监控PID72284，每2秒记录GPU0–4、server /proc/io/stat/status和NVMe diskstats；按启动前偏移保存新raw字节和原事件，不查询缓存载荷、不发HTTP、不发服务信号。持续至服务退出、主动停止监控或启动后3600秒；监控结束不停止用户服务。
- 完整直接部署命令与ready/maps/环境证据：/mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261017T102123Z，其中complete-direct-user-command.txt、predeploy-log-boundaries.json、ready-loaded-service.json。采样为resource-samples.jsonl，事件为native-events.jsonl，原始增量为new-raw-since-deploy.log。
- 用户已获告知可以开始实测。真实请求的读取/Import/L1 publication只引用native原字段，B21及其他未闭环状态不因服务ready自动关闭。

## 27. 新窗口接续：117760-token 用户实测仍未达标（2026-10-17）

本节是当前接续状态和下一步入口；第25节是唯一未闭环计数，第26节保存最小发布修复/构建/部署经过。第11–24节及第26节较早的“尚未用户实测”“未操作8080”等描述属于对应历史阶段，不覆盖本节新事实。用户最新明确：**4269.352 tokens/s仍然不够，B21继续按性能P0处理**。没有授权新的数值门槛，不得自行降低标准或因相对旧版改善就宣布通过。

### 27.1 当前版本和已做/未做

- 源码 `/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`，分支 `fix/pstate-accesslog-silent-20261015`。产品实现/测试 `5e4b53c6`；本次交接文档commit以最新HEAD为准，不把文档提交当新产品库。
- `5e4b53c6`只消除了PublishDirectPagedPrefix按页重复查询全前缀，以及回滚反复重建hole；补native共享raw计时。保留真实页/多模态身份、producer event、generation、pin、L2 lease、原子CommitL1Batch、完整回滚和校验。没有独立user修复。
- B01 `22611e85`、B02核心门 `f5d11ca4`保持；B02原配置第二→第三请求时序仍未闭环，不能把其他受控请求冒充用户本轮续聊证据。
- 当前v4格式、CPU读/校验/拼装、普通H2D仍在；没有接GDS，没有改为GPU-native连续extent，也没有证明本机GDS兼容。GDS不会自动消除校验，不能因追求速度取消完整性。
- 当前仍16项未闭环（确认10、待核查5、性能门禁1）。native计数/单调窗口/来源分离在19–20节已完成当前范围，不能沿用14节旧锚点误称尚未实施；完整L2/压力/生命周期与旧性能门禁仍未通过。

### 27.2 用户原配置真实请求与速度对照

请求 `fastllm-Qwen3.8-27B-FP8-9323f59421b949d89a873118d03381f7`，2026-10-17 10:24:23–10:25:06 UTC / 18:24:23–18:25:06 Asia/Taipei；由用户自行发送，本代理没有代发或重放。原HTTP body/响应/状态码未单独采集，不把前述会话中的“HTTP200”当作本请求已有原始HTTP证据；已证实的是native EOS和Python request_finished status=ok。

| 项目 | 旧用户请求a2b4aaff… | 新用户请求9323f594… |
| --- | ---: | ---: |
| 复用token | 109568 | 117760 |
| 总恢复速度 | 522.233 tokens/s | 4269.352 tokens/s |
| 总恢复耗时 | 约209.8s（由原速率反推） | 27582.640ms（native字段） |
| Import | 193207.231ms | 9102.611ms |
| 应用层读取 | 214.397MiB/s | 206.509MiB/s |

约8.18倍只是两条不同长度/内容请求的日志对比，不是严格配对基准；读取没有改善，不能宣称4GB/s或零回退。用户明确不接受4269作为完成状态。

新请求的native事实：

- input_tokens=121256，L3→L1 source/effective_reused_tokens=117760，missed/prefill_tokens=3496；L1/L2候选均0。
- cache_restore_profile：read_ms=18478.005，import_ms=9102.611，total_ms=27582.640，verified_payload_bytes=4001236655，imported=1。
- cache_import_profile：pre_publication_ms=3239.330，l1_publication_ms=5769.274，elapsed_ms=9008.604，timing_scope=through_l1_publication。不能把pre_publication_ms再伪拆成纯CPU拼装/纯H2D。
- prefill_speed=647.980 tokens/s，elapsed_ms=5395.226；只代表3496-token未命中尾部，不代表整117760-token无缓存反事实速度。
- native generated_tokens=647=1 prefill生成+646 post-prefill decode；最终native_tokens_s=70.173；Python完成事件output_tokens=647、status=ok、elapsed_ms=42969.2、request_total_average_tokens_s=15.06。三种来源/窗口不能混用。
- 截至本节快照仅发现这一条用户请求。没有本轮用户第二请求的完成证据，不外推续聊缓存增长或Vision矩阵已验收。

原始r8日志 `/mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log` 和同名server日志保持原路径、追加历史。部署后独立采集目录 `/mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261017T102123Z`：native-events.jsonl逐条保留raw和原字段，new-raw-since-deploy.log为原日志启动后偏移增量，resource-samples.jsonl每2秒采样。

最新handoff证据 `/mnt/nvme/LLM/0925/logs/ssd-handoff-20261017T105140Z`：user-request-events.json、restore-resource-bracket.json、latest-resource-sample.json、verified-process-scene.json。scene.json保留了原检测把外层检查shell算入的原始结果；实际进程认定用verified-process-scene.json的精确argv匹配，不覆盖历史快照。

既有资源采样括窗10:24:21.716–10:24:51.634 UTC，29.918351385秒，覆盖read+Import并可能含邻近工作：server rchar增31656104218 bytes，read_bytes增4615098368，而verified payload4001236655。约31.66GB逻辑系统调用读对约4.00GB有效载荷是重复读取/校验的强线索，尚未归因；rchar是逻辑读，read_bytes是进程计账物理读，NVMe全机计数又是另一口径，不能互相冒充或声称测得裸盘带宽。

### 27.3 用户服务、监控和原完整直接命令

只读快照：2026-10-17 10:52:53 UTC / 18:52:53 Asia/Taipei，server70894、user colorizer70895仍在，8080监听；GPU0–4模型显存分别14805/14675/14675/14675/5343MiB，空闲P8。GPU5–9当时空闲。maps/inode131754989与下列磁盘库一致；这些都是时间快照，接手必须重新核对，禁止自动重启/停止服务或假定GPU空闲。

- build `/mnt/nvme/LLM/0925/build/request-observability-20261016`。
- 库 `/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/libfastllm_tools.so`。
- SHA256 `a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`。用户服务有实际maps/inode证据，不能仅以磁盘SHA替代映射。
- 用户SSD `/mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016`；原r8日志；GPU0–4、8080、user、KV池818688，原容量和其余参数保持。
- 监控72284，每2秒，启动后最多3600秒（约19:22 Asia/Taipei到期；以真实monitor_start/monitor_finished为准）。监控到期只退出监控，不停止服务。检查进程精确argv及最新采样，不能凭PID存在或历史话术宣称持续监控。
- 上一代理曾让采样持续，却没有及时主动读取用户完成请求，直到催促才分析。接手应立即查看最新请求并阶段汇报；不能把后台采样等同于AI实时分析。不要依赖上一代理的工具PTY/session id。

本次实际执行的完整直接user命令（与13节原始debug命令仅两处mode不同；本节正文与部署目录complete-direct-user-command.txt一致；不是启动包装脚本）：

```bash
CUDA_VISIBLE_DEVICES=0,1,2,3,4 \
CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONPATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages \
LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm:/usr/local/cuda-13.4/lib64:${LD_LIBRARY_PATH:-} \
FASTLLM_OBSERVABILITY_MODE=user \
FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 \
FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_ACTIVATE_NUMA=ON \
FASTLLM_NUMA_THREADS=27 \
FASTLLM_DFLASH_DRAFT_DEVICE=4 \
FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
FASTLLM_MULTIMODAL_PREFIX_CACHE=1 \
FASTLLM_CUDA_SERVING_WARMUP=1 \
FASTLLM_PSTATE_ENABLE=1 \
FASTLLM_PSTATE_REQUIRED=1 \
FASTLLM_PSTATE_GPUS=0,1,2,3,4 \
FASTLLM_PSTATE_NVAPI_LIB=/lib/x86_64-linux-gnu/libnvidia-api.so.1 \
FASTLLM_PSTATE_IDLE_TIMEOUT_S=5 \
FASTLLM_PSTATE_CONFIRM_S=5 \
FASTLLM_PSTATE_POLL_S=5 \
FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
TMPDIR=/mnt/nvme/LLM/0925/build/request-observability-20261016/tmp \
CUDA_CACHE_PATH=/mnt/nvme/LLM/0925/build/request-observability-20261016/cuda-cache \
TRITON_CACHE_DIR=/mnt/nvme/LLM/0925/build/request-observability-20261016/triton-cache \
XDG_CACHE_HOME=/mnt/nvme/LLM/0925/build/request-observability-20261016/xdg-cache \
/home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016 \
  --prefix_cache_disk_gb 128 \
  --prefix_cache_restore_policy always \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 4 \
  --prefix_cache_storage_version 4 \
  --prefix_cache_checkpoint_interval 256 \
  --prefix_cache_checkpoint_jobs 8 \
  --chunked_prefill_size 2048 \
  --speculative_algorithm dflash \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --speculative_num_draft_tokens 8 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  --host 0.0.0.0 \
  --port 8080 \
  2>&1 | \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/build/request-observability-20261016/tools/ftllm/terminal_colorizer.py \
  --mode user \
  --log /mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.server.log \
  --raw-log /mnt/nvme/LLM/0925/logs/debug-user-deploy-20261016-r8.raw.log \
  --tty /dev/tty
```

服务已由用户授权启动并保持运行；此处给的是交接/复现命令，不代表新窗口应再起一个同端口进程。隔离18080测试服务已停止。当前文档更新未构建、未发推理请求、未操作服务或缓存。

### 27.4 下一AI的最小调研与修复批次

本次仅交接，不实施以下待办。先自审和CPU/T0，再收敛一批可合并改动；不因4269仍不足就直接重复长跑。

1. 读取18.478秒优先：src/utils/disk_prefix_cache.cpp::V4ReadRecordCached约2649、Impl::ObjectBytes约4260、V4LoadThreads约5485、LoadWithIdentity约5495、dispatchObjectReads约5642。核对按物理record/offset合并、跨对象/worker重复整记录读和SHA、thread_local 16槽缓存生命周期、每块创建线程、共用catalog/SQL点查、JSON/对象表解析。31.66GB逻辑读提供线索，但不能未测即认定所有项都是根因。
2. L1发布5.769秒同批自审：src/models/qwen3_5_spill.inc::DescribePagedPrefixPages约137、PublishDirectPagedPrefix约1497；include/utils/prefix_cache_page_ledger.h::CanonicalKey与CommitL1Batch约384。检查canonical key/完整多模态extra key反复构造复制、分配与ledger副本，以及末尾Find(identity)诊断副本开销；原全前缀查询重扫已修，不要重新发明第二套身份或取消原子性。
3. 搬运3.239秒前置段仅为聚合窗口：src/models/qwen3_5_persistent.inc Import约3889页级H2D；新raw计时在约3153/3954。没有细分证据前不把它全归H2D，不添加GPU同步计时或额外payload复制来测量。
4. v4使用FASTLLM_PREFIX_CACHE_LOAD_THREADS（默认8）；FASTLLM_PREFIX_CACHE_IO_THREADS不是所有v4读的并发控制。CAPTURE_TRACE与prefix log level两个开关要分别核对；worker thread_local profile若未聚合，不能当全链路分项总耗时。当前用户prefix_cache_log_level=info，结构化native profile在user仍保存，部分旧PrefixCacheDebug文本未启用；不能声称raw已有所有底层分项。
5. 官方成熟方案参考在26.4；可研究批量连续extent、预分配/异步传输、GDS，但当前尚未实施/兼容性未证，不能简单宣称“只接GDS就4GB/s”。PCIe3.0x4编码后理论上限约3.94GB/s，有效带宽更低。不得取消校验、绕过命中、多算prefill或改restore policy掩盖性能。

复现先用host/T0：现存store探针evidence/tools、生产发布抽取test/api/test_qwen35_direct_publish_t0.py等按实际触及路径选择，后者页表为fake、ledger真实，只能证明事务和查询次数，不是SSD吞吐基准。必要GPU验证使用压缩T1、独立SSD与短输入；输入只从测试目录取并先记录大小/mtime/SHA/解析范围。已有用户117760-token请求只读复用，不要求用户再发相同长请求，也不由代理重放100K/147456/256000来定位。用户后续主动测试可以按原事件观察，不能伪造输入来源。

源码自审完成后才构建：同build无并发构建，沿用Cache，显式SM75，make -j30 fastllm_tools；无源码变化不重建。新库构建/host/T0/T1、同源debug/raw、完整性、故障回滚与隔离效果必须区分证据范围，失败立即汇报并停止同一路径，不无效重试。测试/控制变量合并一次完成，阶段中文本地checkpoint。

### 27.5 已有证据与不可恢复的取消项

构建/host/T0/隔离完整证据仍为 `/mnt/nvme/LLM/0925/logs/ssd-publication-fix-20261017`：build-receipt.json、100509-38e3ae08.log、最终T0 100451-1062aae2.log、baseline 100053-df183537.log、live-100843/verdict.json、delivery-receipt.json。SM75、-j36、目标成功、error_count=0；本次增量1个大cpp实测1个cc1plus，不以无故全量重编制造36个编译器。Host43通过/1既有skip；两隔离请求与用户请求不能混为同一数据源。

user必须是debug/raw严格投影，新增/修复先native/debug/raw，再user；无独立计数/计时/合计/猜数/补0/重新tokenize，颜色不动，ready前原样透传，raw/server无ANSI；Vision与Prefix KV分别处理。SSE写出测速、reasoning/answer分账取消，不再询问A/B。旧+0.734%严格门禁仍失败、不重试、不放宽；不能用本次改善宣称零性能回退。禁止修改受保护master/旧build、push/reset/clean、覆盖历史日志/SSD或直接运行旧p0_supervisor.py main。

本次完整可复制接续提示词见 `docs/request-observability-next-window-prompt-20261016.md`；同份纯文本保存在交接证据目录NEXT-WINDOW-PROMPT-20261017.txt。其他入口只维护状态和指针，本文件仍为唯一方案。

## 27.6 B21 记录级预取最小修复（2026-10-17，尚未用户实测）

- 实现/测试提交 `6aaaa367`；源码分支 `fix/pstate-accesslog-silent-20261015`。只改读路径：`src/utils/disk_prefix_cache.cpp` 按块窗口（线程数×3，至少 8）先取块对象、解析 kv 引用，再按 catalog 记录偏移分组，**每条记录只读一次、只校验一次记录摘要、只解析一次对象表**，逐对象仍各自校验摘要；预取结果由既有块循环、装配顺序、`fetched` 去重、进度回调和 `v4 object unreadable` 诊断原样消费。未改 v4 格式、未取消任何校验、未动发布/ledger/lease。

- 根因（T0，隔离 store 副本，357.5 MB 检查点）：块循环按块调用 dispatchObjectReads，每次只有 8 个分片对象且都在同一条记录里；8 个 worker 各自读整条记录、各算一遍 SHA-256。rchar/payload 基线 **5.71x**（2.04 GB / 357.5 MB），strace 按 offset 计数 80 条记录中 50 条被重复读，最坏 16 次、8 个 worker 同读一条。

- T0 验收（同一 store 副本，8 worker，7 个 live root 全部对比基线）：payload、对象数、`hash_order_digest` 逐项一致；rchar/payload **1.07–1.11x**（424.9 MB 检查点 6.09x → 1.11x）；357.5 MB 检查点 load **1030 ms → 671–714 ms**。错误路径（错误 identity、不存在 key）错误码与基线一致；`test/basic/test_disk_prefix_hostlimit` 通过。证据 `logs/ssd-read-amp-t0-20261017T1145Z`（report.json、report-v2-reliability.json、all-roots/、prod-*.json、test-hostlimit.log）。

- 构建：唯一 build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；`cmake -DCMAKE_CUDA_ARCHITECTURES=75`、`make -j36 fastllm_tools`，退出 0、error_count=0、`[100%] Built target fastllm_tools`。新库 SHA256 `f8fb93e205a1f528451d7d1baf5f2d4f7df8c2e39558a543aa398e4d70b92ea2`（与独立候选库逐字节一致）。构建前把旧库 `a90ceb…257b` 移到 `logs/ssd-read-amp-t0-20261017T1145Z/libfastllm_tools.a90ceb-moved.so`，**先保留旧 inode 再链接**，避免截断正在运行的映射；服务 70894 仍在运行旧库（maps inode 131754989），新库需用户决定重启后才生效。

- 仍未完成：用户原配置 117760-token 未重跑，B21 不因本次 T0 改善关闭；按 T0 线性外推读取 18.5 s → 约 6–9 s（±40%），总恢复 27.6 s → 约 15–18 s，恢复速率约 6.5k–7.8k tokens/s，均为估算。剩余串行段（每块 JSON 解析/装配约 190 ms/28 块）与发布 5.769 s 未在本批处理。


## 27.7 B21 突破 10K（2026-10-18 交接状态）

用户 2026-10-17 晚明确把阶段目标定为“先突破 10K”，并继续保留 20K 的最终要求。当前已达成 10K：**128000-token 请求 restore_tokens_s=10545.411（原始 4269.352 的 2.47x），总恢复 12.138 s**。B21 不关闭，20K 仍需把总恢复压到 **≤6.40 s**。

### 27.7.1 本批提交（分支 fix/pstate-accesslog-silent-20261015）

- `6aaaa367` 按物理记录预取读取：记录只读一次、记录摘要只校验一次，7 个 root 内容/顺序/错误路径与基线一致；T0 rchar/payload 5.71x→1.11x。
- `1cfbd09f` `CommitL1Batch` 写时复制 + owners 哈希集 + 逐页诊断只在 `PrefixCacheDebugEnabled()` 时执行。
- `c58ec2a3` 发布七段 native 计时 `cache_publish_profile`；读取默认线程 8→16。
- `af9ebd0a` commit 等锁/持锁计时；新增 `test/api/ssd_ledger_commit_t0.cpp`（真实规模提交基准）与 `test/api/ssd_digest_parallel_t0.cpp`（哈希并行度）。
- `22404c81` 预取流水线：消费窗口 N 时预取 N+1（读取 6694→5281 ms）。
- `4c2ce5fa` 发布准备阶段优化（`seen.find+erase` 取代第二份 12.8 万条字符串集）+ 页身份 extraKey 改 SHA-256 摘要（CanonicalKey 3966→1238 B）；实测 commit 1958→896 ms、发布 4886→2905 ms。
- 回退点：`checkpoint/pre-b21-t0-20261017T1144Z`（2018651f，优化前）、`checkpoint/b21-10k-20261017T2230Z`（4c2ce5fa，10K 版本）。未 push。

### 27.7.2 速度演进（用户自测请求，非严格配对）

| 版本 | restore_tokens_s | 总恢复 ms | 读取 ms | 发布 ms |
| --- | ---: | ---: | ---: | ---: |
| 原始 5e4b53c6（117760 token） | 4269.352 | 27582.6 | 18478.0 | 5769.3 |
| 记录级预取（119808） | 7212.412 | 16611.4 | 7382.1 | 5792.8 |
| +16 线程（121856） | 7372.748 | 16527.9 | 6554.1 | 6241.3 |
| +发布优化 v4（123904） | 7901.542 | 15681.0 | 6694.0 | 5349.7 |
| +预取流水线 v6（125952） | 8750.835 | 14393.1 | 5281.1 | 5475.0 |
| v7（128000） | 8999.362 | 14223.2 | 5341.9 | 5335.6 |
| v8 准备阶段（128000） | 9039.327 | 14160.3 | 5500.9 | 4885.8 |
| **v9 键压缩（128000）** | **10545.411** | **12138.0** | 5369.6 | 2905.3 |

### 27.7.3 v9 实测分段（128000 token / payload 4338626455 B）

- `cache_restore_profile`：read_ms=5369.602、import_ms=6766.121、total_ms=12137.981、verified_payload_bytes=4338626455；`read_mib_s=770.567`、`restore_tokens_s=10545.411`。
- `cache_import_profile`：pre_publication_ms=3841.943、l1_publication_ms=2905.334。
- `cache_publish_profile`：identities=128000、pages=1000；identities 274.3、lease 365.7、callback 618.9、adopt 527.8、commit 895.5（prepare 660.1 / alloc 192.5 / mutate 9.4 / trim 0.07、wait 0）、host 6.5、diag 0；key_avg_len=1238.0 B。
- 另一条短请求（13696 token）：read 797.1 ms、import 563.3 ms、restore_tokens_s≈10064.5，量级一致。
- 结论：读取仍以 CPU 双重 SHA-256 为主（`read_bytes≈0`、页缓存）；9.2 GB 校验在 32 线程可达 3.3 GB/s，但实际只跑出约 1.4 GB/s，瓶颈在管道并行/阶段串行，不在 SSD。

### 27.7.4 当前现场与限制（交接时必须重新只读核对）

- 源码 HEAD `4c2ce5fa`，工作区干净；唯一 build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`。
- 2026-10-18 08:48 +08 快照：**8080 无监听、server/colorizer 已退出、GPU0–9 显存 0、监控 324148 已退出**。原 user 服务（320245）在 22:36 后不再存在；原因未采集，不臆测。新窗口不得自动重启，部署/重启由用户决定。
- r8 raw 最后写入 2026-10-17 22:36:33（3176245 B）；最后一组请求为 v9 的 128000-token 恢复与后续 L1 命中（130048/132096）。
- 证据：`logs/ssd-read-amp-t0-20261017T1145Z`（T0 报告、strace、sweep）；`logs/user-deploy-monitor-20261017T2035Z…2205Z`（每次部署的边界、样本、ready 收据、publish-t0）；`logs/debug-user-deploy-20261016-r8.*`（原始时间线）。
- 构建安全：服务运行时重建必须先 `cp`/`mv` 旧库再链接（保留运行中 inode，避免截断映射），本次已如此执行。
- 页身份 extraKey 摘要是**进程内身份键**压缩（SHA-256 记忆化，按页一次），不改 v4 格式、不落盘；仍保留 256-bit 抗碰撞。

### 27.7.5 到 20K 的剩余预算与下一步

20K 需要总恢复 ≤6.40 s（128000 token），当前 12.14 s：

| 段 | 当前 | 目标 | 手段 |
| --- | ---: | ---: | --- |
| 读取（含双重校验） | 5.37 s | 2.5 s | 读取/校验/H2D 阶段解耦 + 32 线程；已证明哈希聚合可达 3.3 GB/s |
| pre_publication（拼装+H2D） | 3.84 s | 2.0 s | 先补 `cache_h2d_profile`（copy/sync 分段，不增加同步），再分批异步重叠 |
| L1 发布 | 2.91 s | 1.5 s | commit 0.90（prepare 0.66、alloc 0.19）、adopt 0.53、callback 0.62、lease 0.37；继续压 prepare/alloc 与 adopt |

禁止：取消/弱化记录或对象摘要、改用格式不兼容的哈希、跳过命中、额外模型 forward/GPU 同步、长跑定位。20K 若在所有管道优化后仍不可达，必须先给出实测上限，再由用户决定是否改校验/格式，不得自行放宽。

## 28. 2026-10-18 回退窗口：候选优化回退与真实命中复核

### 28.1 当前现场（2026-10-18 11:00 +08）

- 源码 HEAD `1967522f`（docs-only；代码 `4c2ce5fa`）；**无代码改动**，本窗口交接文档有未提交更新（勿 checkout/reset 丢弃）；分支 `fix/pstate-accesslog-silent-20261015`。
- 库 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`；用回退后的源码重新构建，产物与交接库**逐字节一致**。
- 服务 8080 LISTEN，pid 88386（旧库 `ac98f7b3`）；监控 pid 91713（2 s 采样，run `logs/user-deploy-monitor-20261018T1015Z`，10:15 起 3600 s，约 11:15 到期）。
- GPU0–4 已加载：14465 / 14355 / 14355 / 14355 / 4927 MiB（10:17 快照）。

### 28.2 本窗口尝试过的候选（已回退，补丁留档）

候选库 `bfc5a01b` 的改动（全部在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`，5 个文件）：

1. 读取：记录级读取改一次 pread 进未初始化缓冲、按对象直接拷出；block JSON 预取阶段并行解析一次、消费端复用；state refs 与 chunk 预取重叠；默认读取线程保持 16（T0 实测 32 更慢）。
2. pre_publication：`cache_import_profile` 增加 native 字段 `load/state/kv/copy/assemble/h2d/h2d_sync/import_direct_groups`；去掉 `output` 的 4.34 GB 零初始化；布局同构时按页直接从 bundle 字节 H2D（首组逐池 memcmp，不一致全局回退）。
3. 发布：`Record()` 按 pool 并行；adopt 循环每 manager 取一次锁。
4. 尝试过 commit key 复用，T0（123904 身份：682/693 ms vs 716/704 ms）**无收益，已回退该子项**。

T0 结果（357.5 MB 隔离副本，只读）：读取 `load_ms` 基线 478.2 → 候选 203.4/217.0（约 2.2x）；`hash_order_digest=3d4518b7…1989`、哈希字节 358,806,249 与基线**完全一致**；`test_disk_prefix_hostlimit` PASS、direct-publish T0 PASS。

### 28.3 回退原因与 MISS 取证（重要，避免重复误判）

- 用户 2026-10-18 10:2x 明确要求“立刻马上回退”，已回退到 `4c2ce5fa` + `ac98f7b3`。
- 回退前候选库进程（10:02）首条请求 A（91808 token）MISS，`reason=no_published_checkpoint`。取证结论：
  - lookup 只按 `Prefix(ctx,length)`（token + media/position 键）匹配，**不看 KV 内容链**；chain_tip 不同不等于 MISS。
  - v9 检查点是 128000/130048/132096，**比 A 长**，A 不可能使用；A 可用的 ≤91808 检查点（91776 等）是 10-16 另一段，key 不同。
  - A 与 v9 的链：block 0/1 相同，block 2（token 512–768）不同；说明前缀内容在该处已不同。
  - A 在 prefill 中写出 2048–90112；10:30 的 B（92534 token）前缀覆盖 90112，回退后的旧库直接 L3 命中该检查点 ⇒ **候选库写路径/身份键与旧库兼容**，没有证据表明候选改坏缓存。
  - 结论：MISS 的直接原因是“token 长度/前缀对不上”，不是缓存损坏。冷启动后第一条请求若库里没有同前缀检查点，整段重导属正常行为。

### 28.4 回退后真实命中实测（旧库 ac98f7b3）

请求 `fastllm-Qwen3.8-27B-FP8-2999df08dbef41faa2afadd610ac09d7`，输入 92534 token，L3(SSD)→L1 恢复 90112：

- `read_ms=3767.888`、`read_mib_s=782.171`、`import_ms=4758.969`、`total_ms=8528.494`、`restore_tokens_s=10565.992`、`verified_payload_bytes=3090294253`。
- `pre_publication_ms=2824.366`、`l1_publication_ms=1920.651`。
- publish：identities 176.951 / lease 206.305 / callback 401.966 / adopt 347.094 / commit 637.424（prepare 467.601、alloc 139.668、mutate 6.697、trim 0.051）。
- TTFT 12674.659 ms。
- 证据：`logs/user-deploy-monitor-20261018T1015Z/new-raw-since-deploy.log`。

### 28.5 经验教训（已写入 EXPERIENCE.md 8 条）

包含：未逐字获令启停、启动链整体后台化、无 GPU 沙箱启动、反复 kill、`git checkout --` 丢弃改动；命中判定只看 token/media 前缀、检查点长度上限、冷启动首条必 MISS、跨库兼容验证、只读 SQL/链走查、监控前置条件、真实命中数据、后续硬性纪律与当前现场。接手方务必先读 `EXPERIENCE.md` 末尾 2026-10-18 的 8 条。

### 28.6 下一步（由用户决定）

1. 是否重试候选 `bfc5a01b`：若重试，必须后台构建、先跑 read-amp T0（摘要/哈希字节一致）+ hostlimit + direct-publish，再由用户逐字下令部署一次；部署后用“与已发布检查点同前缀且长度 ≥ 该检查点”的请求验证命中，而不是用短于检查点的新请求判断。
2. 20K 预算不变：读取 5.37→2.5 s、pre_publication 3.84→2.0 s、L1 发布 2.91→1.5 s，总恢复需 ≤6.40 s。
3. 任何部署/重启必须先拿到用户对该次动作的逐字指令；不再用选项代替授权。
4. 新窗口提示词：`docs/request-observability-next-window-prompt-20261018b.md`（纯文本同份在 `logs/ssd-handoff-20261018T1100Z/NEXT-WINDOW-PROMPT-20261018b.txt`）。


---

## 29. 2026-10-18 晚：读/发布瓶颈实测、已回退实验与下一步

### 29.1 现场

- HEAD 989be2bc（Revert 重叠实验），工作区干净；部署库 ee86cd0c…1420；服务 pid 77808；监控 81757（logs/user-deploy-monitor-20261018T1810Z）。
- 新增原生事件（只观测）：cache_read_profile（path/disk_ms/digest_ms/extract_ms/records/record_mb/extract_calls）、cache_load_phase（blocks/push/parse/dispatch/join/loop/prefetch_window）、cache_h2d_profile 增 readmany/assemble/h2d/span_bytes/span_copies。

### 29.2 真实命中分解（102400 token，payload 3,495,151,955 B）

| 段 | 值 |
| --- | ---: |
| read | 3632.959 ms（917.499 MiB/s） |
| read_profile | disk 7608.8 / digest 14.2 / extract 11604.8（线程累加）；records 517、record_mb 3741.9、extract_calls 3616 |
| load_phase | join 1632.7、loop 1662.1、push 20.3、dispatch 7.5、parse 0 |
| h2d | state 135.0 / readmany 370.0 / assemble 1876.6 / h2d 800.3 |
| publish | 2110.0（commit 710.9：prepare 526.4、alloc 151.0；callback 484.9；adopt 402.6；lease 233.1；identities 200.3） |
| 总恢复 | 9252.266 ms，11067.559 tokens/s |

判断：read = 盘（7.6 s ÷ 16 ≈ 2.3 s）+ 哈希（11.6 s ÷ 16 ≈ 1.2 s）串行；主线程 400 块仅 28 ms。

### 29.3 实验结论

| 实验 | 实测 | 处置 |
| --- | --- | --- |
| 去掉装配缓冲零初始化 | kv 2733.9→2446.9 ms | 保留（d0345a39） |
| identity 判定放宽 | 无变化 | 观察 |
| scratch 复用 | assemble 1756→1830 ms，无收益；库 c7699331 于 14:48 触发 unspecified launch failure，GPU0–4 掉驱动（后恢复） | 回退，不再使用 |
| A/B 重叠（读 vs 哈希） | read 3633→5118 ms，disk 7.6→15.2 s，extract 11.6→21.1 s | 回退（989be2bc） |
| CanonicalKey 并行预计算 | T0 2.56M 身份 14103.9→13799.1 ms（2.2%） | 未部署，改动撤回 |

### 29.4 硬件实测

- CPU E5-2696 v3（18C36T，AVX2，无 SHA-NI、无 AVX-512）。
- Digest：337 MB/s（1T）/2.86 GB/s（16T）/4.62 GB/s（32T）。
- SHA-512 666 MB/s vs SHA-256 468 MB/s（1.42×，改身份长度与格式）。
- SSD DAPUSTOR 2.9 GB/s（O_DIRECT）；恢复时设备吞吐 1.61 GB/s。

### 29.5 下一步（按证据强度）

1. 读：有界 8+8 流水（总线程不变）或提高 I/O 深度；先 T0 验证线程数不翻倍。
2. 发布：按身份分片并行提交（test/api/ssd_ledger_commit_t0.cpp 可离线验）。
3. assemble：先加真实 memcpy 字节计数；12.8 GB（32768×409408）是推断，未证实。
4. H2D 0.80 s 接近上限，不再压。

### 29.6 纪律

不自动启停/部署；任何 restart/deploy 需用户逐字指令；动作先写 logs/actions.jsonl；构建 -j30+SM75；先 T0 后部署；没实测不报数字。

证据总包：docs/request-observability-b21-evidence-20261018.md（现场核对、今日实测序列、逐段原始事件、实验台账、掉卡事故、硬件实测、未证实项、复现命令）。


## 30. 2026-10-18 有界读流水 T0 否决与计量纠正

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


## 31. 2026-10-18 装配与发布局部优化候选（未部署）

代码5fb9a761：装配预索引/ranges一次解析+按manager批量发布，保留原子提交、回滚、摘要和同步。一次联合T0通过：完整host装配2695.2235→952.0405ms（-64.6768%）、发布函数999.375→809.506ms（-18.9988%）。这不是GPU或端到端实测。后台SM75/-j36构建成功，error=0；候选库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e。

候选未部署：原服务202987仍映射旧库67b72e4e，监控203872，进程/到期须重查。旧版最新真实请求106496token：9333.511ms、11410.068tokens/s，payload主要OS页缓存。20K未达成，不能说优化到极致或硬件到顶。

用户要求重写放最后，先优化并留痕；下一步以候选实机分段/真实字节确定剩余局部优化。不重复失败路线，不自动启停/部署。scratch“已回退”文案与源码不符已记入经验，本轮未动缓冲生命周期。

详见[局部优化阶段证据与重写经验](request-observability-local-opt-20261018.md)。原始证据logs/b21-local-opt-20261018T124307Z/，包括JOINT-T0-RESULT.json、DELIVERY.json、REWRITE-LESSONS.json及所有原始stdout/stderr。


## 2026-10-18 本轮部署就绪与持续授权

2026-10-18 最新部署更新：代码5fb9a761已部署，库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e；服务245447，监控246359，8080 ready、/v1/models HTTP200、KV池818688；日志logs/b21-local-deploy-20261018T131442Z/，ready-loaded-service.json为原始收据。等待用户实际请求，未代发推理；端到端20K尚未验证。

用户最新持续授权已追加LIMITS.md：每轮优化验收/构建成功后直接部署一次、开监控并通知实测，不再重复询问；失败报告、不循环重启或擅自回退。该最新指令覆盖旧“每轮再次询问”的限制解释。下文“候选未部署”为部署前时点历史，不代表当前现场。


## 2026-10-18 21:24 +08 新版实际请求验收

代码5fb9a761 / 库ac560cb1，用户实际请求c825c882de89483da5af2ffa76f6120d：L3→L1有效复用106496token，status=ok，输出696token。原生restore_tokens_s=13030.583、总恢复8172.773ms，read3869.889、import4300.850ms。20K门槛不变：同规模总恢复须≤5324.800ms，仍需减少2847.973ms。

与上一版同106496token的实际记录相比：速度11410.068→13030.583tokens/s（+14.203%），总恢复9333.511→8172.773ms（-1160.738ms）；read3744.738→3869.889（+125.151ms），import5586.885→4300.850（-1286.035ms）。这是一条对一条实测记录对照，不是受控重复全模型A/B。

装配2013.772→631.510ms，state99.530→542.368ms（+442.838ms，原因未定位；state计时在索引构建前结束）；完整host导入至H2D计时3619.223→2592.004ms，不能只报内圈下降。发布1867.603→1677.939ms，lease273.470→24.296ms；callback513.531、adopt478.354、commit316.800ms。commit包含在publish/import中，不重复加总。

新增native计数已实机确认：assemble_bytes=13958643712（13GiB），compare_bytes=0，assemble_segment_visits=425984；复制量未消除。read/校验、索引准备、真实Record/adopt及复制冗余仍需按完整路径归因，不能宣布优化到极致或硬件到顶。

恢复宽包围采样13:24:13.122712Z→13:24:24.003072Z：进程read_bytes增量0B、NVMe读取扇区增量0，约4.11GB逻辑读取来自系统页缓存；不可当冷SSD实测吞吐。之后seq27/28的后台读取不并入本次恢复。

原始证据logs/b21-local-deploy-20261018T131442Z/user-request-1-result.json及user-request-1-events.jsonl；原raw/server与2秒监控持续保留。服务245447、监控246359在本次验收仍运行；未重启、未代发推理。后续成功构建按持续授权部署监控；重写继续放最后。


## 2026-10-18 21:40 +08 全局head映射修复与剩余空间

开始前源码/实测记录已提交，基线3584833d，新增本地回退标签checkpoint/b21-13k-local-opt-20261018T1331Z。修复代码a8e397b6，仅运行时src/models/qwen3_5_persistent.inc一处快速路径条件：全局head范围必须完全相等，且目标尚未填充，才能整块拷贝；否则走原有按范围交集/重复head比较路径。缓冲所有权、H2D、同步、摘要、存储格式与发布事务不变。

发现并离线复现的正确性问题：旧identityLayout只比较head数量和range长度，真实四个TP分片的绝对范围分别不同，等长分片都会覆盖同一目标。git blame定位该条件源自c4b801aa/3a6a9371，并非5fb9a761新增；此前A/B都含该错误，仅比较两版一致会漏检。独立逐全局head参考实现证明旧版输出与预期不同，候选与参考逐字节一致。旧版status=ok/吞吐数字只证明运行完成，不能证明恢复的head内容正确。没有对历史线上对象的语义完整性作保证，也未删除/清理/重写任何SSD缓存。

一次联合CPU T0：23项正确性控制全部通过，包含真实元数据配不同分片字节、FP8/FP16、同head重复内容相同/冲突、空ranges默认、等长不相交目标、缺覆盖、偏移/dtype/范围错误和取消。四组交错性能配对（106496token形状）完整host装配中位数974.8965→535.5680ms（-45.0641%），实际memcpy13958643712→3489660928B（13→3.25GiB）。修复的是映射语义，性能对照的旧版不能作为正确性参考；T0不能外推生产端到端tokens/s。

输入测试/b21-local-opt-20261018-r1/representative-block.json，45620B，SHA256 ca7e975dfc31d4453767d8a6d431078df594f920f400b2fe9fcf9aecadcf772e；只用真实元数据和确定性合成字节，无GPU/推理请求/线上SSD载荷读写。复现test/api/ssd_import_head_mapping_t0.cpp；证据logs/b21-next-local-20261018T1331Z/JOINT-HEAD-MAPPING-RESULT.json、HEAD-MAPPING-PLAN.json及逐进程原始日志。

计时归因纠正：state_ms在tState=importMark()处结束，发生在sourceSegments构建之前。上一节和user-request-1-result.json所写“新增索引准备计入state”不成立，+442.838ms尚未归因；保留旧数值，不能拿它证明索引变慢。已在首次发现时向用户报告。完整导入/总恢复是直接墙钟，不受该归因纠正影响；后续独立拆分线性状态读取/还原后再判断。

剩余局部候选：读/校验3.870s、线性状态state542ms、Record callback514ms、adopt478ms。此轮不混改这些路径，不重复线程翻倍或8+8流水。后台SM75/-j36生产构建中；旧库已cp验SHA后mv保inode，原服务仍运行旧库。构建成功后按持续授权部署一次、监控并通知用户实测；20K尚未达成。


## 2026-10-18 21:51 +08 修复版部署完成

当前代码a8e397b6ed69d548bba00b7beaef5195ff5f0a89，部署库SHA256 68557a2ff26cc5fb56cabb7ee5505e1a61161932dccb85108b8a6e73393ec1ab，inode131758452；服务276244、监控276247（2秒采样，3600秒），8080 LISTEN、/v1/models HTTP200、KV池818688。ready收据logs/b21-head-range-deploy-20261018T1345Z/ready-loaded-service.json，启动参数与上一版逐项相同；原始raw/server无ANSI。已通知用户可实测，代理未发推理请求。新版性能未知，不能沿用旧版13030.583tokens/s作为修复版实测。

构建后台SM75/-j36成功，Built target fastllm_tools，error_lines=0；本轮只重编一个运行时翻译单元，实际编译器峰值1，不把-j36写成36个编译器同时运行。构建前旧库cp验SHA再mv保inode；备份与运行时证据在logs/b21-next-local-20261018T1331Z，回退标签checkpoint/b21-13k-local-opt-20261018T1331Z指向历史基线3584833d（含已知映射错误，仅作用户指定历史回退，不自动回退）。

部署工具曾失败：复制的supervisor保留旧相对RUN目录，创建旧launch-console.log时FileExistsError，在Popen前退出；因此原服务停止后未立即起来，首次PID检查失败。已立即汇报并保留失败脚本/日志，按已授权的同次部署修正为Path(__file__).resolve().parent，完成首次native启动和监控。原服务停止1次，新native实际启动1次；未循环重启、未回退、未修改或删除SSD缓存。详见prelaunch-failure-and-correction.json及supervisor.log，不能把监督器prelaunch记录误算为模型实际启动。

下一步只观察用户实际请求，核对正确范围映射后的assemble_bytes应随恢复规模约为旧路径的四分之一，以及总恢复/read/import/发布与物理I/O条件；字节预期以实际元数据为准。后续局部空间仍有读/校验、线性状态、Record/adopt；本轮未改这些路径，重写仍放最后，20K门槛不变。


## 2026-10-18 21:56–21:58 +08 映射修复版实际请求

代码a8e397b6，库68557a2f，用户请求23328f5f39fe4b32b7e714486deb4fee：输入109504token，L3→L1有效复用108544token，miss960token；请求status=ok，输出6901token，tool_call在request_finished之前。原生恢复速度14878.902tokens/s，总恢复7295.162ms（read3952.559、import3340.598ms）。20K仍未达成；本规模需≤5427.200ms，还需减少1867.962ms。

新增计数已由实机确认：assemble_bytes3556769792B，32768B/恢复token，对比旧错误路径131072B/token减少75%；compare_bytes0，segment_visits434176。assemble631.510→174.115ms、完整host至H2D2592.004→1662.205ms，H2D725.273ms。索引仍有遍历但复制已降到实际所需的四分之一，不能再把assemble当最大热点。

上一条恢复106496token，本次108544token，非严格A/B：速度13030.583→14878.902（+14.184%），总恢复8172.773→7295.162ms（-877.611ms），read+82.670ms、import-960.252ms。state542.368→130.019ms（-412.349ms）原因未定，不能把整个收益归于快速路径修复；旧版独立参考已证实存在映射错误，不能将旧输出当正确性标准。

恢复宽包围样本13:56:54.935092Z→13:57:03.584939Z：进程read_bytes221184B，NVMe432扇区=221184B，逻辑rchar4188095507B，verified_payload3697585835B。载荷主要来自系统页缓存；这次不是冷SSD速度验收，不据此宣布物理SSD到顶。

当前重点：read3952.559ms（总恢复约54.2%）；publish1646.986ms（callback514.165/adopt490.989/commit301.413/identities215.651/lease23.502）。publish包含在import中，commit又包含在publish中，不重复加总。assemble174.115ms与state130.019ms已相对较小，后续先评估读取/校验和Record/adopt的重复工作，不重复已否决的线程翻倍或8+8流水，不开始整体重写。

原始证据logs/b21-head-range-deploy-20261018T1345Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log及2秒采样。代理未发推理，未构建/启停/重启服务。服务276244、监控276247持续运行，代码未变。此处只证明原生恢复计量与CPU参考所覆盖的映射转换，不声称历史SSD缓存语义或完整模型输出已逐条验真。


## 2026-10-18 22:21 +08 JSON交接实验：未通过收益门槛、未部署

开始前代码与实测已提交，基线e2c5329f；本地回退标签checkpoint/b21-14k9-20261018T1402Z。当前实验提交7d9ae33c，标签experiment/b21-json-handoff-20261018T1421Z：保留已校验块JSON，在同一次Load内按原块顺序组装kv，ReadSession复用结果；根描述符仍解析、chain_tip/block_count仍比对，旧fallback保留，摘要/字节/线程/发布事务不变。新增cache_read_json_profile及cache_read_session_profile为native原始计量，未改user投影。

一次实际联合CPU验收共54个进程：7个真实root各full/manifest的14项配对、5项错误/取消/损坏配对，共19项正确性控制全部通过；另冷/热各4组交错配对，返回完整state指纹、bundle顺序和每个载荷摘要一致。冷缓存415.996181→396.816924ms（-4.6104%），热362.0524885→338.942527ms（-6.3830%）。冷样本物理读取375554048B、热样本0B。未同时满足本轮预设的冷热均至少5%收益，因此不采用部署，不调参、不补跑，不把门槛改为“有一点收益就算通过”。该5%仅本轮离线实验筛选标准，不替代用户20000tokens/s目标。

候选确实复用28块JSON（reused_blocks28/parsed_blocks0），session build约0.5ms；但较多既有行验证/元数据收尾工作仍在store段，主循环从约2ms增至126–137ms。工作移到store不等于工作消失，完整会话才是正确计时边界。本轮不足以归因生产read中约1.88s差额，更不能外推端到端达标。根5单次full控制190.860→216.380ms，属于非配对性能控制的波动，不隐瞒、不拿它独立定性生产回归。

准备阶段工具错误均保留并即时报告：批量读行越界；源码匹配空格检查失败；日志命令提取误选；既有actions.jsonl非标准行导致解析失败。均未写入源码，随后停止该脚本链，改直接补丁。首次联合调度因守卫漏认真实客户端断连而拒绝，0测试执行；依据原raw的Abort disconnected request与空闲GPU样本修正守卫后才执行上述唯一测量联合验收。没有反复性能重试或模型推理。

输入测试/b21-json-handoff-20261018-r1/manifest.json，SHA256 396e7f14dbaeb4648c3ab298f41e4bd706a9e1d237cf53dfa01419810fcedd9d。源为历史SSD/t0-read-amp-20261017T1145Z的独立inode副本；所有实际读取/输入hash、冷/热控制、stdout/stderr、错误均先记后做。探针构建后台SM75/-j36成功。证据logs/b21-publish-hash-20261018T1402Z/JOINT-SESSION-MEASURED-RESULT.json与EXPERIMENT-CLOSEOUT.json；SESSION-T0-BUILD.json为构建收据。

本轮未构建生产库、未部署、未启停、未回退源码、未发任何模型请求。线上仍a8e397b6/68557a2f，服务276244、监控276247（到期另核对），最新用户验收仍108544token/14878.902tokens/s、7295.162ms。当前源码HEAD包含未达本轮收益门槛的实验，绝不能把它当已部署/已验收通过版本。用户要求失败即停、回退须明确指令，因此实验仅提交封存；是否回退源码后继续发布Record/adopt方向需用户决定，不擅自reset/clean或丢弃改动。


## 2026-10-18 22:25 +08 用户要求本轮直接实测

用户最新原话“我要实测，不达标再决定”：候选代码7d9ae33c、源码d0ed5c0f已19项正确性通过，按用户指令直接构建并部署一次，开启监控、ready后通知实际请求。旧的“冷/热均至少5%才部署”仅代理离线筛选，本轮不再阻止实测；原离线结果保留，不改写为通过。最终20K目标不变；实测后由用户决定是否保留或回退。

生产后台构建SM75/-j36进行中，旧库68557a2f已cp验SHA再mv保inode，旧服务276244仍运行；本轮run为logs/b21-json-trial-20261018T1425Z。服务参数沿用、输入仍由用户实际请求，不重跑已完成离线探针、不修改缓存或格式。构建/部署失败即时报告，不自动循环重试。


## 2026-10-18 22:31 +08 JSON复用候选已部署、等待实测

用户“我要实测，不达标再决定”已执行：代码7d9ae33c（构建源码HEAD d0ed5c0f，后续仅文档74d2cb47），生产库SHA256 0e901bd8cf73c4eb806645bde7bba3dd4c14232004810acb738726af24a784ad，inode131758577。后台SM75/-j36构建成功、Built target fastllm_tools、error_lines0；增量编译器峰值2，如实记录，不写成36个同时编译。旧库68557a2f已cp验SHA后mv保inode。

服务348849、监控348852（每2秒，3600秒），8080已ready、/v1/models HTTP200、KV池818688；实际映射新inode、raw/server无ANSI，新增cache_read_json_profile/cache_read_session_profile格式已在新库确认。原配置argv逐项一致，原服务停止1次/新native启动1次，监督器无失败，未代发推理，未重跑离线测试，未回退或清理缓存。已通知用户现在可以实测。

日志与完整命令logs/b21-json-trial-20261018T1425Z/；ready-loaded-service.json为就绪收据，PRODUCTION-BUILD-RESULT.json为构建收据，USER-AUTHORIZATION.json保留最新指令。离线cold4.61%/hot6.38%数据与未过代理5%筛选的事实保持，但不再阻止用户本轮实测。20K性能尚未证明，候选无已知实际请求结果；上一版14878.902tokens/s不移植给候选。实测不达标时先报告，由用户决定是否保留或回退，不自动启停。已验证回退标签checkpoint/b21-14k9-20261018T1402Z仍保留。


## 2026-10-18 22:34 +08 JSON复用候选实际恢复18871.140tokens/s

用户实际请求c873e2e73e5749958054ea0cdc6c2ac8，输入121265token，L3→L1有效复用120832token、miss433token，status=ok、输出409token。代码7d9ae33c/库0e901bd8。native restore_tokens_s=18871.140，总恢复6403.005ms，read2610.388、import3790.389ms。20K仍未达成：本规模需≤6041.600ms，还需减少361.405ms；不自动回退，实测结果交用户决定。

472块JSON全部复用、parsed_blocks0。新native session计时store2607.664/build1.941/total2609.605ms，确认元数据交接实际生效。host至H2D1822.819ms，其中state134.310、ReadMany429.602、assemble187.136、H2D802.378ms；assemble_bytes3959422976B（每token32768B），compare_bytes0。publish1929.547ms，其中identities243.834、lease27.337、callback628.370、adopt568.859、commit341.213ms；publish包含在import中、commit包含在publish中，不重复加总。

与上一版主参考108544token/14878.902tokens/s/7295.162ms相比，本次多恢复12288token（+11.32%），速度+26.8315%，总时间少892.157ms。read3952.559→2610.388（-1342.171ms），import3340.598→3790.389（+449.791ms）。checkpoint/token量/冷热不同，属于真实记录对照，不能宣称严格同输入A/B或全部收益均由一个改动造成。

物理I/O宽包围UTC14:33:52.711152至14:34:01.431025：进程read_bytes394874880B，NVMe771240扇区=394874880B；rchar4690593381B、verified_payload4102453595B。是物理SSD与系统页缓存混合供数，载荷仍主要页缓存，不是全冷SSD验收。上一版物理读取216KiB，不偷换为相同冷热条件。后续a1568a298a534869b0d89e16cd80f147为L1命中，单独处理，不把其manifest后台读取算入本次SSD恢复。

经验：28块离线样本冷4.61%/热6.38%不能替代472块实际请求；此前代理5%筛选不应阻止用户指定实测，更不能取代用户20K目标。离线正确性/小样本性能/整机实测必须分开报告。原未过离线筛选数据保留，不改写；本次实际改善也不外推为全场景保证。

原始证据logs/b21-json-trial-20261018T1425Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log与2秒监控。服务348849/监控348852持续运行，未重新构建、启停或回退，未代发任何推理请求；已立即向用户报告速度与361.405ms差距。


## 2026-10-18 23:10 +08 复用块验证、元数据存活与三版CPU证据

已验证回退点926dac6a/tag checkpoint/b21-18871-before-audit-20261018T144931Z保持。阶段代码a4893674先消除同一immutable Json重复ParseBlockRow/内容摘要，消费后move掉预取Refs，只保留KV；最终代码a90ac85a进一步令manifest在store临时对象释放后才组装KV，复用同链已成功的验证结论；完整恢复仍复用预解析JSON。每个块仍在producer做链键/内容摘要校验，record与payload SHA256、H2D/同步/线程数/格式/发布事务不变。

第一轮联合111进程证明CPU收益但旧约10MiB元数据内存增量未去掉，保留证据未部署。针对已测未解决的存活问题修改源码后，最终修订做一次完整联合111进程验证，未调参重复相同源码；包含20组会话控制（7root full/manifest、错误身份/key、取消、损坏和4线程/窗口12跨3窗口），7项块形状/链/内容摘要负控制，以及冷热各4组三版交错与两种metadata规模各4组三版交错。

最终相对当前18.8K代码：cold399.408034→269.4265725ms，hot340.6151085→214.473321ms；manifest小256.9419675→197.6397225ms、大334.389252→251.627923ms。loadCPU分别2646.3705→2500.424、2857.7835→2726.252、271.6335→211.1665、353.4155→268.5955ms。full整体maxRSS720970→720842KiB、721068→720982KiB；manifest整体maxRSS59508→53510KiB、75794→65896KiB。所测time/CPU/peakRSS/residentRSS均未比用户留档18.8K版本更差。

对更早preJSON e2c5329f不能称绝对零成本：大manifest整体maxRSS65318→65896KiB（+578KiB），after-loadRSS65938→66022KiB（+84KiB），原+10MiB量级已明显降低但残差保留；full load阶段peak较preJSON仍约+2MiB，而整体peak下降约6MiB。最终报告resource_cost_observed=true是对preJSON的严格差值，不等于比当前线上更差，不改写该事实，也不再以自设5%筛选阻止有证据的实测。全GPU/并发/写盘/输出正确性和20K仍需独立证据，不宣称全局无退化。

测试计数证明正常28块由legacy/current各56次ParseBlockRow降为candidate28次（每块一次），同样缺字段/错误链/错误内容均fail closed；state指纹/顺序和每个载荷SHA逐项一致。输入测试/b21-metadata-validation-20261018-r1/manifest-with-pipeline.json；原始证据logs/b21-metadata-validation-20261018T1453Z/及manifest-lifetime/，最终JOINT-RESULT.json与CPU-DELIVERY.json。探针后台SM75/-j36，测试无GPU/模型请求、无线上cache操作。

准备清单曾因多余括号SyntaxError在执行前失败，已报告，未开始测试或改现场；原始stdout/stderr保留。源码自审/三版CPU范围通过后按用户持续授权构建最新版本、部署一次并监控通知实测；不得因CPU比例直接报生产tokens/s。


## 2026-10-18 23:17 +08 元数据验证/存活候选已部署

当前代码a90ac85a（含a4893674），源码构建HEAD5b52b106；库SHA256 99bd5a4bc78234243dc0defad0ad3b5c0dfa16386cca5c515440a3ab935e7fe6，inode131758730。生产后台SM75/-j36构建成功，Built target fastllm_tools、error0；本轮增量编译器峰值1，如实记录，不为制造36编译器做无意义全量重编。旧库0e901bd8已cp验SHA后mv保inode，回退点checkpoint/b21-18871-before-audit-20261018T144931Z保持。

服务420430、监控420433（每2秒，3600秒），ready/8080、/v1/models HTTP200、KV池818688、实际映射新库、raw/server无ANSI。旧server348849停止1次，新native启动1次，监督器无失败，无自动回退；服务argv与原版逐项相同。代理没有推理请求，只有model-list readiness读取。已立即通知用户现在可实际请求。

完整run logs/b21-metadata-deploy-20261018T1511Z/，ready-loaded-service.json、PRODUCTION-BUILD-RESULT.json、deployment-command.json保留对应原始收据；最终CPU证据logs/b21-metadata-validation-20261018T1453Z/manifest-lifetime/JOINT-RESULT.json。CPU联合范围通过、相对当前18.8K所测全部time/CPU/RSS不更差，不等于全GPU/预填充/解码/并发/写盘无退化证明；preJSON约0.6MiBmanifestpeak残差及full阶段peak差值已记入前节，不删改。新版端到端尚无用户实测，不能把旧18871.140或CPU百分比当新版速度。


## 2026-10-18 23:20 +08 元数据验证候选实际19728.365tokens/s

用户请求01f7ba77c84e4bc99d3ad758933fb162，代码a90ac85a/库99bd5a4b；输入124235token，L3→L1有效复用122880token、miss1355token，status=ok，输出388token。原生恢复速度19728.365tokens/s，总恢复6228.595ms（read2335.043、import3891.498ms）。没有达到20K；本规模必须≤6144.000ms，仍差84.595ms，不能四舍五入或按接近目标算通过。

上一条120832token/18871.140tokens/s/6403.005ms，本条多恢复2048token（+1.6949%），速率+4.5425%，总时间少174.410ms。read2610.388→2335.043（-275.345ms），import3790.389→3891.498（+101.109ms），其中publish1929.547→2027.633（+98.086ms）。保留增加段，不把读取下降称全局无退化；token/checkpoint/冷热不同，非严格生产A/B，不能把全部4.54%归因为代码。

480块JSON全部复用，parsed_blocks0；session store2332.005/build2.192/total2334.198ms。host至H2D1819.230ms：state91.485/ReadMany447.656/assemble193.389/H2D824.000ms；assemble_bytes4026531840B（32768B/token），compare_bytes0，segment_visits491520。publish2027.633ms：identities259.187、lease28.761、callback677.395、adopt564.725、commit361.659（prepare130.737/alloc191.186）ms。publish⊂import、commit⊂publish，不能重复加总。

物理读盘宽包围UTC15:20:04.634106→15:20:13.371695：进程read_bytes98304B，NVMe192扇区=98304B，rchar4762457624B、verified_payload4169931555B；载荷几乎全部系统页缓存。上一条候选物理394874880B，所以不能当相同冷/热，更不能说冷SSD已达19728。跨事件单调时间约6226.669ms与total6228.595ms计时边界略有差别，tokens/total算19728.365707与native值在显示精度内一致，未混入L1速度或输出速度。

原始证据logs/b21-metadata-deploy-20261018T1511Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log与2秒监控。服务420430/监控420433保持，未发额外推理、未构建/重启/回退。CPU111进程非退化范围与preJSON残差仍按上一节，不把这次status=ok当完整模型语义/预填充/解码/并发/写盘全局保证。


## 2026-10-19 09:09 +08 显式物理直读已部署，等待用户请求

用户要求“立刻马上重启，必须是直读测试”。保留10f167b2/005f059a，新增d380bf35 opt-in FASTLLM_PREFIX_CACHE_DIRECT_IO=1：v4记录O_DIRECT，4096对齐，遇错不回落buffered，摘要/格式不变。一次CPU批次110记录控制+36区间控制通过；实际FD标志/对齐/不回落/热文件物理读均核验。仅文件级探针，无GPU或模型推理测试；证据见下述run CPU-RESULT.json。

后台SM75/-j36生产构建通过，error0；只重编一个单元，编译器峰值1，不全量重编制造线程数。运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc，库85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1。旧候选894a3182已cp验SHA并mv保inode，确认用户请求空闲后旧服务67913停止一次，新服务110577启动一次；监控110595每2秒、3600秒。8080 PID归属、/v1/models200、加载库SHA/inode、KV818688、raw/server无ANSI及环境/直读启动声明核验通过。代理推理请求0，未清页缓存，未GPU复位/重启，未自行回退。

物理20K未验收：历史19728.365及22690.640属于热/混合诊断，不能冒充物理盘速度。待用户初次L3请求后核对io_mode=direct、direct_read_calls/bytes、进程物理read_bytes与NVMe扇区，再按native完整恢复tokens/total_ms评判；不代发或自动重复测试。

本轮原始证据logs/b21-physical-direct-preparation-20261019T084940803083/（CPU/BUILD-RESULT.json、deployment-command.json、ready-loaded-service.json、raw.log、resource-samples.jsonl），实现和复验范围见[物理直读模式](request-observability-physical-direct-20261019.md)。源码runtime提交与后续docs-only HEAD须区分。


## 2026-10-19 09:11 +08 首条真实物理直读用户实测与验证边界

请求a3b171edef4b4060a1661f481a700d33：d380bf35/库85b6b417，L3→L1复用124928token，payload4237409515B；status=ok，输出206token。native restore_tokens_s=18273.477，总恢复6836.575ms（read3072.102/import3762.212）。20K需≤6246.400ms，仍需减590.175ms，未达标。

实际io_mode=direct、direct_read_calls=1262、direct_read_bytes=4800638976B。lookup开始至cache_result的2秒监控宽包围中，进程read_bytes与NVMe扇区增量也均为4800638976B，三方精确一致；包含记录头/打包/对齐字节，非只算payload。运行时源码、库SHA/inode、实际direct环境均已核验。首次有相应O_DIRECT和物理盘证据，历史19.7K/22.69K缓存供数成绩不计物理验收。

有效结论范围：物理直读测量真实、记录级字节/错误回归通过、用户请求成功。没有同条件完整物理A/B，不能据此保证两项优化的净收益，更不能保证预填充、解码、并发、写盘、长期内存和全模型输出均无退化。direct对齐分支需要在string内整理数据，可能增加CPU开销；buffered默认路径的字节/错误一致不等于性能全项已测。保留此候选用于版本控制，不等于全局性能验收通过。未代发推理/性能测试，未启停、回退或调整其他变量。

本请求原始证据logs/b21-physical-direct-preparation-20261019T084940803083/user-request-1-result.json、user-request-1-events.jsonl、raw.log、resource-samples.jsonl。所有本轮运行文件、CPU生成片段/构建配方和经验已冻结当前完整字节前缀快照，二进制保留原inode/副本并记录SHA；Git跟踪完整[证据清单](request-observability-physical-direct-evidence-20261019.json)，原始文件不删改。10f167b2/005f059a/d380bf35的源码与测试已提交，此阶段仅提交实测、边界和回退留档。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。


## 2026-10-20 请求全阶段每秒状态修复（修复分支，未部署）

修复分支 `fix/request-phase-heartbeat-20261020`，代码检查点 `0c97b019`；master 保持 `5aeae878`。每秒 phase_status 先产生 debug/raw事实，再由user复制显示；Python准备和native执行独立计时，真实阶段/计数与unknown分开。联合CPU原生三模式通过，Python首轮4个错误子用例已定位并最小修正，受影响10项复验通过；两个native context用例因源码树无库未执行。全新SM75/-j36后台构建中，未部署、未代发GPU请求。卡死根因未确认，不把观测修复当作死锁已解决。详情见[本批证据与限制](request-phase-heartbeat-20261020.md)，原始证据在 `logs/phase-progress-fix-20261020T013307419007Z/`。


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
## 2026-10-20 推理每秒状态（新分支实现，当前线）

分支 `feat/inference-per-second-status-20261020`（基于 master `5aeae878`，不复用 `fix/request-phase-heartbeat-20261020`）。要求：推理期间每秒打印、空转也打印、一秒内多条全部输出、带时间戳与 CPU/内存/GPU；`user` 是 `debug/raw` 的严格投影，后端日志始终 debug，终端与 `--user-log` 才是 user 视图。

实现与证据见 [inference-per-second-20261020.md](inference-per-second-20261020.md)：native `category=progress event=progress` 与 python `python_callback_interval` 两条来源分源显示；请求级 1s pump 保证空闲每秒一行；资源值由进程级单例每秒采样一次；`--user-log` 在无终端时保留 user 视图。CPU 42+8+5 项通过，真实 raw 回放 208/208 一一对应。

未闭环：服务侧重建仍报 `v4_record_length`，与离线探针（可解码全部 9,694 条）不一致，已加 offset/type/seq 诊断。旧 `SSD/20261019` 经用户同意可舍弃。


## 2026-10-20 推理状态与容量首批修复补充

本节对应用户本次批准的首批范围；代码 742a2fda，测试夹具 c2136f1d，持久缓存公开 getter 修正 777f0cb9。验收与构建收据见 docs/inference-status-capacity-repair-20261020.md；真实 GPU 表现尚未验收。

- user 每秒主状态仅选择 raw 的 progress/request_status。该事件 measurement=native_status_snapshot，由 Python 复制原生只读快照并附进程/主机/服务 GPU 资源快照，先写入 raw/debug 后再投影。
- progress/progress（Python Callback、events/s、python_callback_tokens_s）和 decode/native_decode 的周期累计均速完整保留在 raw/debug，不进入 user。user 在 native_generation_summary 显示 native_average_tokens_s；API request_finished 仍在 tool_call 之后。
- prefill 按既有原生 forward 分块返回点更新完成 token、单调时间窗口和速度，排除 Vision 编码；不改变 chunk 配置、不增加 GPU 同步、不以 kernel 已提交冒充已完成。不具备新完成样本时 pending，样本过期则 stale，不能把 0 回调当 0 tokens/s。
- L1 user 显示限制所需 K/V/TP 池的 used/free/total token 槽位。free 是未占用页；包含可回收 trie 的 allocatable_tokens 单独保留在 raw/debug，不把各层/卡副本累加成 token。
- L2 已用量读取真实池 state.bytes，独立于 FASTLLM_PREFIX_CACHE_SPILL_STATS；按实际上限产生 GiB 字段。SSD 使用不 DrainForRead 的 CapacityObservation，显示 control.log 物理字节相对实际配额的余量，保留 inflight 账。余量不是特定 checkpoint 的写入保证。
- 容量 busy/disabled/unavailable 与资源 pending/stale/unknown 明确显示，不把查询失败或未初始化填成 0。
- 资源由进程单例采样，GPU 按 CUDA_VISIBLE_DEVICES 与 PCI/UUID 解析，无法确定范围则 unknown。GPU max 是服务可见卡最大利用率，GPU memory total 是这些卡的设备级已用显存合计，并非本请求独占用量。load1 仅留在 raw/debug。
- user 不独立计时、不查询缓存、不重算容量、不合并不同来源窗口；颜色表及加载 ready 门保持，server/raw 无 ANSI。

本补充不关闭多次请求缓存失效、B21、长上下文或旧缓存遗留事项，也不授权自动部署、重启或代发推理。


2026-10-20 本补充阶段收尾：代码/CPU-T0/构建产物通过，未部署；首轮两项夹具失败和一次 private store 编译失败已实际修正，原始记录保留。最终证据与限制见 docs/inference-status-capacity-repair-20261020.md 最终交付收据，不代表真实 GPU/性能验收。


## 2026-10-20 用户实测后的精简显示与语言补充

本节按用户最新明确反馈覆盖前文“user每秒拼接资源”及“所有终端固定标签仅英文”的范围解释。代码23928787，证据见 docs/user-terminal-compact-20261020.md。

- user每秒主行只保留真实阶段、原生速度和完成/输出token。GPU列表/利用率/显存、进程/主机RAM、window、sample age及资源采样状态只留raw/debug。
- L1/L2/SSD容量从同一raw事件复制成独立行；首次、阶段/状态/配额变化显示，不给每秒主行重复拼整段。
- --user-language en|zh默认en，仅ready后user固定标签与user.log生效。中文不进入server/raw；debug/off与加载阶段原样。数值、时间、公开ID、原始错误详情、输入/模型输出/模板不翻译。
- 原生采集、ABI、缓存、速度计量与库不变；仅交付独立Python显示脚本，当前实例不热改。
- 68项CPU/CLI及实际raw回放通过；用户请求68条原始状态仍有68条简短进度，容量独立5行。原始失败与修正记录保留。新脚本尚未由本代理上线，无新增模型请求。


## 2026-10-20 断连终态与真实事实修复交付


## 最终交付收据：构建完成，等待用户切换实测

记录时间：2026-10-20T15:38:14.747142+00:00。
- 新构建：build/debug-evidence-repair-20261020-r1/production。
- 原生提交5a4b2d04；最终Python提交b8e46241；100个Python文件逐项SHA一致，manifest明确区分来源。
- 库SHA256：d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d。
- cmake/make rc0，-j36，编译进程峰值68，error0，仅SM75；ldd无缺失、4项ABI齐全。
- 119项联合首轮的3个问题经定向22项修正复核关闭；原生raw原skip补跑通过。独立review复现容量-3与正常-1尾片取消两种handle复用误abort，最小Python修正后受影响29项全通过；最后新包原生库依赖的2项mocknative上下文检查全通过0skip，原先待新库检查已闭合。保留所有首轮失败；不把这些当成GPU推理验收。
- 真实raw en/zh/debug回放全部无损；user资源诊断隐藏，debug保留采样/所有权和候选拒绝事实。
- 中文：bash /mnt/nvme/LLM/0925/logs/debug-evidence-repair-20261020-r1/deployment/DEPLOY-ZH.sh
- 英文：bash /mnt/nvme/LLM/0925/logs/debug-evidence-repair-20261020-r1/deployment/DEPLOY-EN.sh
- 两个脚本syntax通过，READY-RECEIPT为ready_for_user_start_not_executed。用户自行停止旧前台服务后运行；8080占用将拒绝启动，脚本不杀旧进程。新日志使用独立user-deploy-debugrepair目录，避免混多PID。
- 终端/user.log为en/zh user投影；server.log/raw.log完整debug，启动阶段原样，prefix_cache_log_level显式debug，DIRECT_IO仍0。
- 助手没有部署/启停/发模型请求/写生产SSD；最后只读8080为PID260000，6个保护文件SHA/inode全匹配。master5aeae878未改，57项历史删除未暂存。
- 源码提交：ca4e4629（主候选）、5a4b2d04（首轮修正）、b8e46241（独立review终态句柄修正）；文档提交另记。

### 交付边界

已修复代码并完成CPU/构建/产物范围：断连终态与心跳停止；缺观察源不再伪造缓存失败；已释放native handle不误abort复用请求；阶段/容量采样时钟、SSD时间范围、bounded原始诊断来源。
尚未验收：真实GPU请求和性能。客户端/代理为何断连（30d6bbf5约58.885秒）未归责；用户插件注入导致前部系统文本替换有实际token证据，但插件源码未查；内存增长不等于泄漏，未证明OOM。上述事项不能因本次构建通过而关闭。

最终权威收据：logs/debug-evidence-repair-20261020-r1/FINAL-RECEIPT.json、build-artifact/ARTIFACT-RESULT.json、deployment/READY-RECEIPT.json。旧历史表述保留，不以其PID/验收状态覆盖本节。


## 2026-10-20 用户授权部署与监控现场


## 监控与部署阶段收尾（2026-10-20T15:51:55.482449+00:00）

独立监控已修正控制器事件误分类并连续三轮成功，仅监控进程替换，服务/显示进程未动；原误告警和撤回记录保留。现监控PID289253，每5秒，截止2026-10-20T17:49:14Z（本地10月21日01:49:14）。当前记录真实用户请求0；启动核验通过，推理与断连收尾实机验收仍待用户发起。

最新PID284807/284806、8080与实际库SHA再次核对通过；master仍5aeae878。最终收据 logs/debug-evidence-deploy-20261020T154610584958Z/DEPLOYMENT-RESULT.json。user日志路径 logs/user-deploy-debugrepair-20261020T154610621587450Z-284801/user.log；完整debug为同目录raw.log/server.log。


## 2026-10-21 活跃请求停滞证据补充（9bb1d7dc，验收进行中）

旧版debug完整保存已有事件，仍不足以保证普通status查询/输出线程自身堵塞时保留现场。本次增加独立native诊断registry与Python watcher，debug请求期间运行；off/user不采集，不在启动或无请求空闲时生成诊断。user仍为原始debug/raw投影。

启用新诊断必须设置FASTLLM_DIAGNOSTIC_LOG_DIR到logs下专用目录，FASTLLM_DIAGNOSTIC_STALL_SECONDS默认15秒。持续无实际phase/token/chunk完成进度或指定真实等待达到阈值时，独立写request-*.json及events.jsonl并fsync；main raw引用文件路径/SHA/字节数，logger堵塞时独立文件仍保留。主日志不是额外诊断文件的替代品，报障需一起提供。采集失败、权限错误、队列或配额到顶必须作为真实状态保存，不伪造成功。

字段含public request id/native handle/各自generation、实际OS wall和monotonic时钟、native operation/resource/tid/start/end/elapsed、Python捕获时栈、/proc线程wchan/syscall/kernel_stack/status、进程与主机内存及模块maps。native operation读取与线程采集为先后观察，不能描述为同一原子时刻。OS时钟同步状态明确not_verified，未校时不承诺外部绝对时间。

原生栈只是在同代次/operation/resource/tid首次入口捕获的8帧，最多16类，可能提前耗尽，后续真实等待仍有操作/资源/线程/时间并显式label_budget_exhausted；它不是当前native用户态栈。Python/proc证据也有线程/字节上限与权限限制。进程滚动10分钟最多16份/16MiB、单请求最多16份/16MiB、每段无进展最多3份；真进度恢复episode，配额到顶显式记录恢复时点，128MiB诊断目录预算不自动删除历史。

CPU联合140项0失败0错误1源码无库skip已通过；fresh SM75/-j36构建和GPU5–9两请求验收尚未完成。该设计加强故障定位证据，不代表所有卡死根因已修或所有故障都无需复现。最终结果见docs/debug-evidence-stall-20261021.md和logs/debug-evidence-stall-20261021-r1。


## 2026-10-21 最终验收与API取消后的原生收尾

当前部署native9bb1d7dc/Python61b70c2d、r2完整包，8080/API71839。新独立诊断在一次GPU5–9实测实际落盘3份，已用入口地址符号化与线程优先关联核验；完整结果及失败修复证据以debug-evidence-stall-20261021.md末节为准。

API request_finished取消终态不代表已经提交的GPU/native forward可立刻中断。实机显示取消后约1.034秒的prefill/first_token/native progress和abort cleanup仍是底层真实事实：debug/raw必须保留，不能笼统当作Python幽灵循环删掉。user已经完成的public request不得被这些事件重新激活；最近4096终态owner有界保留，warning/error不隐藏，新publicID复用handle正常，纯显示不改原字段或时间戳。

生产已按用户最新授权部署，未代发推理，等待用户复现原历史长卡顿；记录能力的验收不是原卡顿根因修复验收。


## 2026-10-21 CPU忙GPU闲停滞与账本修复交付

实际生产复现证明不能以CPU低负载作为请求停滞告警前提：nativeCPU约100%单核、GPU全0、token不推进同样必须留痕；旧错误条件已被独立11fixture规则取代，当前monitor140878。API取消也不代表native返回，应保留nativepending及后续排队证据；原始行身份有非法追加Auto时明确拒收/留badline，不拼造新请求ID；日志来源积压/时钟旧则标记source_unreliable，不能伪报精准阶段。

账本ObserveL1超限重复全表扫已actual-header CPU复现并最小有界修复，生产3ae254c1/API139495已ready。功能/源码/CPU/构建/部署和用户复现验收分开，当前真实复现仍待用户。详见cache-ledger-stall-repair-20261021.md最终节。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
