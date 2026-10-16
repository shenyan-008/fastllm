# FastLLM 请求观测最终合同（2026-10-16）

本文是当前用户要求、前面讨论和纠正意见的合并版本。它优先于此前任何“用户摘要”或“过滤日志”的临时实现。当前代码还没有完全满足本文；在全部验收门通过前，不得称为完成。

## 不可违反的核心

原始推理时间线是不可修改的事实源，属于最高优先级约束：

```text
原始启动/加载/推理输出
        │
        ├── 原样保存到 raw/debug 记录
        │
        └── 从原始事件提取字段，生成 user 展示
```

任何展示层都不能先删除、重排、合并、改写或猜测原始事件，再把结果当作原始数据。颜色只能改变终端显示颜色，不能改变文本、数值或顺序。

每条原始推理事件必须在产生时记录：

```text
seq
monotonic_timestamp_ns
source
public_request_id
native_handle（如果有）
raw_event
```

`seq` 和时间戳用于还原顺序；不能依靠 stdout/stderr 到达时间事后猜测。

## 加载阶段

从进程启动到服务 ready 的加载阶段完全保持现有行为：

- Namespace、模型加载、GPU 分配、权重加载、NCCL、warmup、KV cache、DFlash 初始化和 Prefix SSD 初始化原样保留；
- 不删除、不摘要、不改写、不隐藏加载行；
- 只允许在终端副本上添加颜色，原始加载文本和顺序必须保留；
- user/debug/off 都不能改变加载行为；
- ready 之后才进入推理展示规则。

## 推理阶段的原始数据类别

推理阶段必须保留真实数据，并明确来源；不能把不同来源加工成一个数字。

### 缓存与 Prefix Cache

显示并记录：

- `source_tier=L1`：GPU 直接复用；
- `source_tier=L2`：主机内存命中，随后提升到 L1；
- `source_tier=L3`：SSD 命中，读取并恢复到 L1；
- `source_tier=MISS`：没有缓存命中；
- `source_tokens`；
- `effective_reused_tokens`；
- `promoted_to`；
- lookup、read、restore、promote 的真实耗时；
- SSD `read_mib_s` 和 `restore_tokens_s`；
- Vision cache 作为缓存类别的独立来源/子类型。

同一批 token 只能计一次。L2/L3 提升到 L1 不能再重复计为 L1 命中。

### 预填充

保留原生真实数据：

- prefill token 数；
- prefill elapsed；
- prefill tokens/s；
- 数据来源必须标明是 native scheduler 还是其他来源。

### 解码与输出

解码和输出是两个来源，不能混成一个速度：

- native scheduler/decode 的真实速度和运行窗口；
- API 实际输出 token 增量和输出速度；
- 每秒窗口必须使用真实的窗口时长和 token 增量；
- 如果两个来源数字不同，原样保留并标记来源，不能挑一个伪装成唯一事实。

### DFlash

保留真实 DFlash 数据：

- draft token 数；
- accepted token 数；
- 每个草稿位置的接受率；
- draft/verify 的速度和耗时；
- 所有字段标记 `source=dflash`。

### 请求生命周期

保留：

```text
request_received
first_token
progress
request_finished
warning
error
```

`request_finished` 必须只在真实完成点产生；工具调用不能出现在 finished 之后。若不同来源报告的完成 token 数不一致，必须记录 mismatch，不能选择一个覆盖另一个。

### 工具调用

`tool_parser_selected` 是请求准备阶段信息；真正的 `tool_call` 必须出现在模型输出产生之后。用户模式默认显示实际工具调用和结果，parser 选择可以简化显示；debug 保留完整 parser 原始事件。

### 运行状态

推理阶段可以显示真实运行状态：

- alive；
- pending；
- context usage；
- 实际 batch/active sequence；
- P-State 状态变化。

P-State 成功本机 `/metrics` 轮询的 access-log 静默属于内部行为；不应把轮询访问刷到用户终端。

## 模式

```text
FASTLLM_OBSERVABILITY_MODE=off    # 默认，普通 FastLLM 输出不改变
FASTLLM_OBSERVABILITY_MODE=user   # 加载原样；推理生成用户投影和颜色
FASTLLM_OBSERVABILITY_MODE=debug  # 加载原样；推理原始底层数据原样显示/保存
```

`off` 保持原有行为、字段和输出顺序；所有 FastLLM 运行时终端与日志文案统一使用英文。用户输入、模型输出和对话模板中的中文属于数据，不在此规则内。

`debug` 的终端诊断边界是 `INFO:     Uvicorn running on ...`：该行之前只原样透传启动日志，不过滤、不重排、不着色；该行之后才显示完整推理 raw timeline。

`user` 模式不是另一套数据源，而是 raw timeline 的展示投影。它可以提取缓存命中 token、SSD 速度、prefill/output 速度和完成状态，但所有数字必须能追溯到一条原始事件。

`debug` 模式显示完整原始事件，包括 `seq`、时间戳、native handle、scheduler、DFlash 和所有底层字段。

## 用户终端应看到的内容

加载阶段原样显示。ready 之后，用户投影可以是简洁的人类可读行：

```text
[请求] ea460204
[缓存] L1 GPU 命中 · 11904 tokens
[工具] 调用 FunctionCallParser
[预填充] 11976 tokens · 7.55s · 1585.9 tokens/s
[首 token] 7.55s
[解码/native] 55.5 tokens/s
[输出/API] 22.8 tokens/s · 已生成 114 tokens
[完成] EOS · 114 tokens · 12.36s
```

SSD 命中示例：

```text
[缓存] L3 SSD 命中 · 86656 tokens · 恢复到 L1
[SSD] 读取 1850 MiB/s · 恢复 1240 tokens/s · 1.24s
```

这些是对 raw timeline 的投影，不是重新计算出来的替代事实。原始事件必须单独保留在 debug/raw 记录中。

## 颜色

颜色只作用于终端副本，不能进入 raw/server.log：

| 大类 | 子类 | 色系 |
| --- | --- | --- |
| 缓存 | L1/L2/L3/MISS/Vision/reused | 同一青蓝色系的近似色 |
| 预填充 | token、耗时、速度 | 浅蓝色系 |
| 解码/输出 | native、API output | 深绿/亮绿色系 |
| DFlash | draft、accepted、accept rate | 紫色系 |
| 请求 | received、first token、finished | 灰白色系 |
| 工具 | parser、tool call、tool return | 洋红色系 |
| 运行状态 | alive、pending、context、P-State | 靛蓝/紫罗兰色系 |
| 警告 | timeout、fallback、mismatch | 橙黄色系 |
| 错误 | failure、restore error、server error | 红色系 |

大类使用明显不同的色相，同类使用相近色。加载阶段不套用推理过滤规则。

## 验收门

1. raw/debug 记录包含加载和推理完整原始事件；无事件被 user 过滤器先行删除。
2. raw 事件的 `seq` 单调递增；来源、request id、native handle 可追溯。
3. user 展示只投影 raw 数据，不生成无法追溯的数字。
4. L1/L2/L3/MISS 来源和有效复用 token 不重复计数。
5. SSD lookup/read/restore/promote 都有真实耗时和速度；未知字段不伪造为 0。
6. prefill、native decode、API output 速度分开并标明来源。
7. 工具调用发生在 finished 之前；不出现 finished 后的 tool_call。
8. 加载阶段内容与原有输出一致，user 模式不能把加载吞掉。
9. user 终端有颜色；raw/server.log 无 ANSI。
10. off/user/debug 三态均有独立回归测试。
11. T0 覆盖 L1-only、L2-only、L3-only、MISS、L1+L2 分段、慢 SSD、恢复失败和 mismatch。
12. T1 压缩配置通过后，才做一次最小实机验收；不跑 147456/256000 长跑定位。

## 当前状态与后续顺序

当前 HEAD 的代码已经追加 mode、缓存段和结构化事件原型，但仍需把 raw timeline 与 user projection 分开，并恢复加载原样透传。下一步顺序固定为：

1. raw tee/记录器先保存完整输入行；
2. ready 前加载原样透传；
3. ready 后由 raw 事件生成 user 投影；
4. debug 保存原始底层数据；
5. 修复 cache fallback、工具完成顺序和多来源 mismatch；
6. T0/T1/一次最小实机验收。

## 当前修订：真实缺口与实现门禁（2026-10-16）

本节是当前权威修订，覆盖本文早先把原型描述成“待收口但字段已足够”的表述。

### 多模态缓存身份

纯文本 GPU 页使用普通页键；`PrepareMultimodalPrefixCache()` 为图片请求构造 `qwen35-image-prefix-v1` 页键。SSD `Prefix()` 对候选长度之后的图片 span 不加入图片摘要，因此同一文本前缀可能出现纯文本 L1 不命中、L3 SSD 命中的结果。当前 `L3=31360` 实测只能证明 SSD 选择成功，不能证明 L1/L2 忙碌。修复目标是在图片位于缓存前缀之后时复用前置纯文本 L1 页，并在事件中记录 `key_namespace`、`candidate_tokens`、`selected_tier` 和 `selection_reason`。

### L1/L2 混合账本

L2 是 L1 的溢出扩展。一个连续前缀可以由 L1 前段和 L2 后段组成；必须记录：

```text
l1_resident_tokens
l2_host_tokens
combined_local_tokens
l2_promoted_tokens
l2_query_status=ok|busy|disabled
duplicate_pages
first_gap_page
```

当前实现的 `QueryPagedSpillPrefix()` 是按页面合并 L1/L2，但外层进度字段可能把 combined 长度标成 L2；这在修复前不能作为用户事实。

### 速度与时间

当前 raw 事件中的 native `decode_tokens_s`、Python callback `output_tokens_s` 和 `request_finished output_tokens_s` 分别是不同窗口/分母；当前没有 HTTP/SSE 写出边界的客户端实际接收速率。因此 user/debug 必须标注来源，不能称其中任何一个为唯一“用户收到速度”。native 事件还只有 monotonic 时间；必须在事件产生点增加 `timestamp_utc`，不能由 colorizer 的接收时刻补造。

### 思考 token

当前 API 虽有 `reasoning_content` 解析路径，但观测账本没有真实 `reasoning_tokens`/`answer_tokens` 分账，usage 默认 `reasoning_tokens=0` 不能使用。必须从真实 reasoning/answer 边界统计；无法取得真实分段时显示 `unknown`，不能估算。

### 当前验收阻断项

上述四项完成前，不得宣称 L1/L2/L3 用户数字、客户端实际输出速度或思考 token 数已完成。off 兼容、加载原样、raw/debug 无损和 user 子集合同继续有效。

## 新窗口权威交接修订（2026-10-16 r2）

本节覆盖本文此前的旧原型状态，必须作为新窗口的当前事实源。

### 当前版本与构建

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 阶段 checkpoint：`1c137a7a`（保存当前请求观测修复快照，未声明最终验收）
- 构建：`/mnt/nvme/LLM/0925/build/request-observability-20261016`
- 构建约束：`CMAKE_CUDA_ARCHITECTURES=75`、`make -j36 fastllm_tools`
- 最新动态库 SHA256：`6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`
- 构建目标通过，`error_count=0`；当前运行服务尚未重启，不能把新库行为当成已实机验收。

### 当前 checkpoint 已实现

1. 图片位于缓存前缀之后且位置仍是普通文本位置时，前置页使用纯文本 L1 key；图片页及其后续页保留多模态 key。
2. L1/L2 查询记录 `l1_resident_tokens`、`l2_host_tokens`、`combined_local_tokens`、`l2_query_status`、duplicate page 和 first gap；合并长度不再直接冒充纯 L2。
3. native/Python raw event 在产生时增加 `timestamp_utc`，保留 monotonic 时间。
4. user 投影放行 Vision encode、lookup、hit/miss、restore、encode-end 真实事件。
5. 无 GPU 多模态 key probe、terminal colorizer、request progress、P-State、prefix-cache host tests 已通过。

### 已拍板与仍待拍板

- **已拍板**：输出速度采用服务器 SSE 写出边界统计。字段必须明确标为 server-side SSE/write-boundary，不能声称是客户端网络 ACK 速度；当前 native 52–99、Python callback 约24、request total average 73.98 仍不得混称。
- **仍待拍板**：思考 token/回答 token统计口径。必须在原生 token-ID 分账与 `reasoning_content` tokenizer 文本计数之间由用户选择；在选择前不得实现或显示 reasoning 数字。

### 下一步唯一顺序

1. 新窗口先读本节及 `AGENTS.md`、`TASK_STATUS.md`、final contract、handoff、next-window prompt。
2. 先向用户确认 reasoning token 口径；没有选择就停止，不改代码。
3. 选择确定后，把 SSE 写出边界和 reasoning/answer 分账作为同一批最小改动实现。
4. 一次性完成 host tests、T0/T1、最小图片实机验收和 raw/user/debug/off 矩阵；不拆成可合并却分散的多轮验收。
5. 阶段性汇报并提交新的中文 Git checkpoint；未通过就停止并汇报，不重复预见性失败。

禁止：重启当前旧服务、直接长跑 147456/256000、修改 `fastllm/master`、reset/clean、扩展无关功能、把未知速度或 reasoning token 猜成 0。
