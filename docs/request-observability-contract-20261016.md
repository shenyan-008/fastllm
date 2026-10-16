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
- 源码阶段 checkpoint：`1c137a7a`
- 文档合并 checkpoint：`a4bf096f`；本节后的最新口径以当前用户修订为准。
- build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`
- 最新动态库 SHA256：`6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`
- 构建：SM75、`make -j36 fastllm_tools`、目标通过、error_count=0。

已实现并构建：

- 多模态前置 L1 key 修复；
- L1/L2 candidate 和分段账本；
- L2 busy/duplicate/gap 状态；
- native/Python UTC 时间；
- Vision user 事件投影；
- 相关 host tests 和无 GPU key probe。

尚未完成：

- 新库重启后的图片实机验收；
- native decode 计数、计时窗口和 user/debug 原始字段一致性审计与验收；
- 当前审计已发现：Qwen3.5 进度在 EOS/停止控制 token 过滤和部分预填提交判断之前统计 `acceptedTokenLists.size()`；Python callback 进度仍将自身速率别名为 `decode_tokens_s`。这些缺口未修复，不能宣称当前速度真实可靠。

已取消：SSE 写出测速、reasoning/answer token 分账。当前服务未重启；本次 SSE 未提交改动已撤回，未进入动态库。

## 12. 一次性实施与验收顺序

用户要求：可合并的不冲突改动必须一次完成；可合并的测试/控制/变量必须一次验收；不得一点一点拆分浪费 token。

下一窗口必须按此顺序：

1. 读取本文件、AGENTS、TASK_STATUS、handoff、next-window prompt 和 actions.jsonl；
2. 依据用户最新定义，只审计和修复原生推理输出速度及缓存真实来源显示；reasoning/answer 与 SSE 测速不做；
3. 在同一批最小改动中完成原生计数/计时、Python 诊断来源区分及 user/debug 投影；
4. 一次性安排 host tests、T0、压缩 T1 和最小图片实机验收矩阵；实机前先记录可提前复现判定；
5. 阶段汇报并提交中文 Git checkpoint；
6. 失败、无有效进度或预见性失败立即汇报并停止。

禁止 reset、clean、push、修改 `fastllm/master`、覆盖旧 build/SSD、跑 147456/256000 长跑或扩展无关功能。

验收矩阵必须一起覆盖：off/user/debug、L1 GPU、L2 主机、L3 SSD、MISS、L1 前段 + L2 后段、token 不重复、多模态前置 L1、Vision L1 命中/未命中、SSD 恢复耗时与速度、原生推理输出速度。每项分别记录源码状态、host/T0/T1 证据和新库实机证据，缺一项不能称为最终完成。
