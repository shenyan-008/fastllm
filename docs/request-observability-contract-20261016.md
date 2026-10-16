# FastLLM 用户可见请求观测与三层缓存日志合同

本文定义用户模式下应该看到什么、debug 模式保留什么，以及 Prefix Cache 的 L1/L2/L3 统计如何做到可核对。它补充 `docs/prefix-cache-three-tier-contract.md`，不改变三层缓存本身的存储合同。

本文是后续实现和验收的口径。当前分支已经有事件格式、请求进度和终端着色的原型，但现有进度字段仍有口径缺陷；在本合同的可靠性门通过之前，不能把当前 `l1_reused_tokens/l2_reused_tokens/l3_reused_tokens` 当作产品事实。

> **最终合同指针（2026-10-16）**：无损原始推理时间线、加载原样透传、user 投影和 debug 原始数据显示以 [`request-observability-final-contract-20261016.md`](request-observability-final-contract-20261016.md) 为准。

## 目标

用户默认只需要一条有顺序、可读、能帮助判断请求是否卡住的事件流：

1. 请求开始和公开 request id；
2. 缓存来源、命中数量和恢复耗时；
3. 预填充数量、耗时和速度；
4. 首 token 延迟；
5. 输出数量和实际输出速度；
6. 工具调用状态（请求使用工具时）；
7. 正常完成或失败原因、总 token 数和总耗时；
8. 会影响用户判断的警告和错误。

内部 scheduler、DFlash 草稿接受率、页池占用、`alive/pending`、旧版 `[Decode]` 行和逐检查点 SSD tracing 属于 debug 或 metrics，不进入默认用户终端。

## 模式边界

请求观测必须是显式选择的模式，不能改变普通 FastLLM 的默认终端输出：

```text
FASTLLM_OBSERVABILITY_MODE=off    # 默认，保持既有 FastLLM 输出
FASTLLM_OBSERVABILITY_MODE=user   # 部署时启用，输出统一用户事件并允许终端着色
FASTLLM_OBSERVABILITY_MODE=debug  # 输出详细诊断到 debug 文件，不刷用户终端
```

`off` 不产生新的用户 progress/cache 事件，也不启动颜色管线；它保持原有行为、字段和输出顺序，运行时文案统一为英文。`user` 只输出本合同中
列出的请求、缓存、耗时、速度、完成和错误信息。`debug` 才能输出 DFlash 接受率、scheduler
状态、页池、迁移、ticket 和逐阶段 SSD tracing。`server.log` 在所有模式下都必须是纯文本。

P-State 自轮询的成功本机 `/metrics` access-log 静默属于内部行为，与观测模式独立；P-State
状态变化只有在 `user` 或 `debug` 模式下才作为事件展示。

## 三层缓存的真实含义

| 名称 | 位置 | 对请求的含义 |
| --- | --- | --- |
| L1 | GPU paged KV 页池 | 页面已经在 GPU，可以直接复用 |
| L2 | 主机内存 spill | 页面从 L1 溢出到主机，需要提升回 GPU 才能使用 |
| L3 | SSD v4 durable checkpoint | 页面需要从 SSD 读取、校验并恢复到 GPU |

L2 是 L1 的容量扩展，L3 是持久层。一个请求的命中统计必须按**来源页面区间**计算，不能把同一批 token 同时加到 L1、L2、L3。

每个缓存段至少要有以下字段：

```text
source_tier                 # L1 / L2 / L3 / MISS
promoted_to                 # NONE / L1
source_tokens               # 该来源实际提供的 token 数
effective_reused_tokens     # 只计一次的有效复用 token 数
lookup_ms                   # 查找耗时
restore_ms                  # 恢复/提升耗时
read_mib_s                  # 只有 L3 读取时存在
restore_tokens_s            # 恢复 token 速度
```

典型情况应这样解释：

```text
L1 直接命中：source=L1 promoted_to=NONE effective_reused_tokens=N
L2 命中：source=L2 promoted_to=L1 effective_reused_tokens=N
L3 命中：source=L3 promoted_to=L1 effective_reused_tokens=N
未命中：source=MISS effective_reused_tokens=0
```

如果一个请求的前缀分成两个区间，前一段在 L1、后一段在 L2，必须分别记录两个区间；不能因为 L2 页面随后被提升到 L1，就把后一段重复计成 L1 和 L2。L3 恢复也同理：来源是 L3，目标是 L1，不能把一次恢复重复算成两个命中。

## 当前实现的已知问题

以下问题必须在用户模式启用分层命中显示前修复：

- Python `RequestProgressReporter` 目前把接口返回的 `cached_input_tokens` 放进 `l1_reused_tokens`，但它没有 L1/L2/L3 来源信息；这只能叫 `cached_input_tokens`，不能叫 L1 命中。
- C++ 原生 handle（例如 `request=0`）还没有稳定映射到公开 request id，用户无法把底层缓存事件和请求对应起来。
- C++ progress、Python progress、旧 `[Decode]` 和 DFlash `pos_accept_rate` 来自不同线程和不同输出流，当前没有统一序号，显示先后不能当作真实时间线。
- `phase=prefill` 的窗口可能同时包含 decode；应使用 `prefill`、`decode`、`mixed` 明确表示窗口内容，不能用一个阶段名掩盖混合统计。
- 未测量的字段不能打印成 `0.0`。例如没有走 SSD 时可以省略 SSD 字段；来源未知时必须使用 `unknown`。
- `decode_tokens_s`、旧 `[Decode] Speed` 和 API 实际输出速度的分母不同，不能在用户界面并排当成同一种速度。

## 用户模式事件

用户模式最多保留以下事件：

```text
request_received
cache_result
prefill
first_token
progress
tool_parser_selected / tool_call
request_finished
warning / error
```

一条用户可读的缓存结果应接近下面的形式：

```text
[cache] source=L2 promoted_to=L1 reused=16384 tokens restore=42.1 ms
[cache] source=L3 promoted_to=L1 reused=86656 tokens read=1850 MiB/s restore=1240 tokens/s
[cache] source=MISS reused=0 tokens
```

预填充和输出必须拆开：

```text
[prefill] tokens=10974 elapsed=9.1 s speed=1199 tokens/s
[first-token] ttft=9.3 s
[output] tokens=715 speed=22.8 tokens/s
[finished] reason=eos output_tokens=715 elapsed=31.4 s
```

周期进度可以每秒输出一条，但同一个 request 在一个时间窗口内只能有一条统一 progress 事件；不要同时输出 Python 一条、C++ 一条和旧 `[Decode]` 一条。短请求没有达到一个完整窗口时，只输出首 token 和完成事件。

## Debug 模式

以下内容只进入 debug 文件或 metrics，不进入默认终端：

- DFlash 每个草稿位置的 `pos_accept_rate`；
- scheduler 的 `alive`、`pending`、`context usages`；
- 内部 batch 速度和 kernel 统计；
- L1 页、L2 spill、迁移保护和队列深度；
- SSD manifest、对象、checkpoint、read-profile 和 import-profile 明细；
- 原始 C++ handle、内部 ticket 和逐线程 tracing。

debug 输出也必须使用同一个公开 request id，并带内部 `span_id` 或 `source` 字段，不能依靠颜色或输出顺序猜测关联关系。

## 事件顺序与输出通道

所有用户可见事件必须经过一个统一记录器，至少包含：

```text
seq
timestamp_monotonic_ns
request_id
category
event
```

`seq` 在进程内单调递增。终端和 `server.log` 使用同一条纯文本事件记录；终端着色器只负责展示，不改变顺序，不从 stdout/stderr 的到达顺序推断时间。

`server.log` 永远不能包含 ANSI 控制符。终端可以显示 ANSI 颜色，但颜色不是语义来源；事件字段本身必须足够让无色日志完成分析。

## 颜色层级

颜色使用 ANSI 256 色。大类使用差异明显的色相，同类状态使用相近色相和明暗度：

| 大类 | 事件 | ANSI 256 色建议 |
| --- | --- | --- |
| 缓存 | L1 / L2 / L3 / MISS / reused | 51 / 45 / 39 / 33 / 51 |
| 预填充 | prefill、prefill speed | 111 / 117 / 123 |
| 输出 | first-token、decode、output speed | 40 / 46 / 82 |
| 工具 | parser、tool call | 201 / 207 / 213 |
| 生命周期 | request received、finished | 250 / 252 / 255 |
| P-State | 状态变化（默认可隐藏） | 129 / 135 / 141 |
| 警告 | timeout、degraded、fallback | 214 / 220 / 226 |
| 失败 | request/server/cache failure | 196 / 202 / 208 |

缓存未命中是正常结果，不能使用错误红色；SSD 读取失败、校验失败或恢复超时才是警告或错误。

## 可靠性门

用户模式开启前必须通过以下检查：

1. 每个缓存段只有一个 `source_tier`，没有重复计数；
2. `effective_reused_tokens` 不超过本次输入 token 数；
3. L2/L3 提升到 L1 时，来源 token 和目标 token 能逐段对上；
4. SSD 的 lookup、read、restore、promote 时间来自同一单调时钟，并能计算真实 MiB/s 和 tokens/s；
5. 未测字段为 `unknown` 或省略，不伪造为 0；
6. API `cached_input_tokens` 与原生账本的 `effective_reused_tokens` 一致，否则记录明确的 mismatch；
7. 每条用户事件都有公开 request id 和单调 `seq`；
8. 纯文本日志中 ANSI 数量为 0，终端展示只改变颜色不改变文本；
9. L1-only、L2-only、L3-only、L1+L2 分段、MISS、SSD 慢读和恢复失败各有独立测试；
10. 旧 `[Decode]`、DFlash 接受率和内部 scheduler 行不会混入默认用户事件流。

## 实现顺序

1. 先增加 `off/user/debug` 模式门，默认不改变 FastLLM 终端行为。
2. 建立原生 handle 到公开 request id 的映射和统一事件序号。
3. 将缓存恢复结果改成按段记录 `source_tier/promoted_to/effective_reused_tokens`。
4. 在 SSD lookup、read、restore、GPU promote 的真实边界采集耗时和吞吐。
5. 将 Python 的 `cached_input_tokens` 改名为不带层级含义的字段，禁止伪称 L1。
6. 合并 C++、Python 和旧 scheduler 的用户进度，只保留一条统一 progress 事件。
7. 把旧 Decode、DFlash 和内部统计移到 debug/metrics。
8. 按上面的 ANSI 256 色层级更新终端展示，并保持日志纯文本。
9. 先做 CPU/T0 分层合同测试，再做压缩 T1，最后做一次最小实机验收；未通过可靠性门前，不宣称 L1/L2/L3 命中数据已对用户可用。

## 当前修订：off/user/debug 方案与实测纠正（2026-10-16）

- `off` 是默认、独立兼容路径；不启动新事件投影，不改变原 FastLLM 加载/推理日志。
- `debug` 是完整 raw 时间线，用于排查；`user` 是其严格子集，不得拥有另一套推算数据。
- 当前 L3 图片请求的真实原因是多模态 L1 页键命名空间与 SSD key 规则不一致，不是已证实的 L1/L2 忙碌。
- 当前 L2 是 L1 扩展；混合前缀必须拆出 L1 resident、L2 host、combined 和 promoted，不能用“较大的一层”替代。
- 当前没有客户端实际接收速度，也没有真实思考 token 分账；这些必须列为 `unknown`/未完成，不得用 callback 或默认 0 冒充。
- SSD 恢复已有底层 `read_mib_s` 和 `restore_tokens_s` 时，user 可以同时展示两个真实字段；不能自行从字节速度推算 token 速度。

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
