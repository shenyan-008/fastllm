# FastLLM 请求观测 off/user/debug 方案、实施计划与验收合同

本文是本任务唯一权威方案文档。所有实现、验收、交接和新窗口工作都以本文为准；其他相关文档只记录当前 checkpoint 或引用本文，不重复定义方案。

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

## 7. 多模态缓存规则

多模态有两套独立缓存：

1. 文本/KV Prefix：L1/L2/L3/MISS；
2. Vision embedding：Vision L1 命中/未命中/恢复/编码。

当前已确认的根因：

- 纯文本 L1 页使用普通页 key；
- 多模态页使用 `qwen35-image-prefix-v1`；
- 图片位于候选缓存前缀之后时，SSD `Prefix()` 不把后续 image span 加入候选 key；
- 因此同一文本前缀可能出现纯文本 L1 不命中、L3 SSD 命中。

实现要求：

- 图片在缓存前缀之后、位置仍是普通文本位置时，前置页继续使用纯文本 L1 key；
- 图片页及图片之后继续使用多模态 key；
- user/debug 显示 Prefix 层命中和 Vision 层命中，不能合并成一个“图片命中”。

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

- L1/L2/L3/MISS/Vision：同一缓存色系不同颜色；
- Prefill：蓝色系；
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
- 文档口径 checkpoint：`5050fc30`；更早合并 checkpoint 为 `a4bf096f`。
- build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`
- P0 动态库 SHA256：`cb5e0bf05ee483f4477e46e227295f0d74ea08333586cd4d3fe621c030a2e440`
- 完整构建日志：`/mnt/nvme/LLM/0925/logs/build-p0-identity-only-20261017.log`。
- 构建：SM75、`make -j36 fastllm_tools`、`[100%] Built target fastllm_tools`、`error_count=0`。

当前用户限定的批次只处理多模态 P0：追加图片后，仍在 L1 的前置文本不得因图片加入而错误退到 SSD；不得以额外预填充、SSD 读、GPU 同步或大块复制换取命中。不在本批次扩展速度或其他观测功能。

P0 已实现并通过原有无 GPU 验证：

- 独立 snapshot identity 使图片位于候选之后时匹配已有文本快照。
- 图片在候选内时仍严格匹配图片 key、位置、摘要、token、provenance 和 MTP/DFlash 状态。
- 捕获、L1 finder、L2 finder 和 SSD Import 使用同一身份规则；查询不重新哈希、不分配、不读 SSD、不增加 GPU 同步或大块复制。
- identity host probe、实际生产 finder 抽取 T0、既有五组 host 文件测试通过；收据：`/mnt/nvme/LLM/0925/logs/host-p0-batch-receipt-20261017.json`。

本轮自审纠正：现有 `Prepare()` 已先查询本地 L1/L2，排除长度不超过本地候选的 SSD；导致本次 P0 的是有效 L1 长度被身份检查错误归零。更长 SSD 的 Import 会 pin 并复用重叠 L1 页、跳过重叠 H2D。不能把 `localLength > 0` 改成无条件提前返回，否则可能把 SSD 可恢复的后段变为额外 prefill。该粗暴策略未实施；不将现状宣称为“任意短 L1 都禁止更长 SSD”的严格顺序验收通过。

尚未完成及本轮停止原因：

- 图片实机验收尚未完成，不能声明 P0 已解决。此前只完成 text seed；`/mnt/nvme/LLM/0925/SSD/p0-live-remaining-20261017-candidate` 的 3072-token checkpoint 已 durable，原始关停日志为 `durable=3 failed=0`。只读 immutable SQLite 会忽略 WAL，不能据空表判断 seed 不存在。
- 既有配对 HTTP 墙钟中位耗时增加约 0.734%，严格门禁失败，不能据此证明 native decode 因果退化，也不能宣称零性能损失；原始证据：`/mnt/nvme/LLM/0925/logs/p0-precise-scope-20261017/strict-performance-gate.json`。没有重跑该失败路径。
- 新增 Save/Load 序列化往返、张量消费后保留 spans 的无 GPU 探针，首次编译失败：测试配置把第三方 json11 的 `range-loop-construct` 警告升级为错误，退出码 2。原始日志：`/mnt/nvme/LLM/0925/logs/t0-snapshot-source-compile-20261017T003908Z-028bb01f.log`。
- 已将第三方编译与探针自身的 `-Werror` 分开，未重新编译或运行；增补探针状态为待验证。按失败即停规则，本轮未重试、未重建产品库、未启动 GPU 实测。
- 本轮未启动服务；此前自有验收服务已停止。未修改 `fastllm/master`、旧 build 或旧 SSD。

完整请求观测任务仍有 native decode 计数/计时、缓存显示等缺口，未纳入当前 P0 批次。SSE 写出测速、reasoning/answer 分账保持取消。

## 12. 一次性实施与验收顺序

用户要求：可合并的不冲突改动必须一次完成；可合并的测试/控制/变量必须一次验收；不得一点一点拆分浪费 token。

下一窗口必须按此顺序：

1. 读取本文件、AGENTS、TASK_STATUS、handoff、next-window prompt 和 actions.jsonl；
2. 以用户最新限定的多模态 P0 为范围；先处理第 11 节真实停止状态，不能重复旧性能失败路径或默认重跑完整矩阵；
3. 增补探针的第三方编译配置已修正但未验证。产品源码仍为已构建的 `22611e85`；无产品变化不重复构建，不将待验证测试算作通过；
4. 获准继续验收后，合并不冲突的必要 host/T0 与最小图片短跑。实机前记录提前复现判定：身份/finder/序列化应先在 CPU 复现，真实 Import、页池和恢复后追加图片才需要 GPU；最小顺序为隔离重启、同一 text-A 从 SSD 恢复、同一真实 assistant 历史追加图 1、重复图 1、更换图 2。保留独立 raw、终端、加载库映射和 SHA256，证明原文本命中 L1 且同段不再 SSD 恢复；
5. 阶段汇报并提交中文 Git checkpoint；
6. 失败、无有效进度或预见性失败立即汇报并停止。

禁止 reset、clean、push、修改 `fastllm/master`、覆盖旧 build/SSD、跑 147456/256000 长跑或扩展无关功能。

验收矩阵必须一起覆盖：off/user/debug、L1 GPU、L2 主机、L3 SSD、MISS、L1 前段 + L2 后段、token 不重复、多模态前置 L1、Vision L1 命中/未命中、SSD 恢复耗时与速度、原生推理输出速度。每项分别记录源码状态、host/T0/T1 证据和新库实机证据，缺一项不能称为最终完成。
