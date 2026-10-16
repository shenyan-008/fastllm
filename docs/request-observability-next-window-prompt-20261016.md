## 权威修订：新窗口必须先处理的真实问题

先读 `docs/request-observability-final-contract-20261016.md` 的“当前修订与未完成门禁”，再工作。不要把下方旧 prompt 中“原型已完成”的文字当成当前状态。

必须优先完成：

1. 多模态页键/SSD key 一致性：图片在可复用前缀之后时，保留前置纯文本 L1 命中；记录 key namespace、span、candidate length 和选择原因。
2. L1/L2 混合账本：记录 `l1_resident_tokens`、`l2_host_tokens`、`combined_local_tokens`、`l2_promoted_tokens`，同一 token 只计一次。
3. L2 查询状态和 duplicate owner/first gap 诊断；不能把 try-lock busy 当成 0。
4. 真实 HTTP/SSE 客户端接收 token 速度；不得把 native、callback、全请求平均三个数字混为输出速度。
5. reasoning/answer token 分账；没有真实分段数据就显示 unknown，不显示伪造 0。
6. native 事件产生时记录 `timestamp_utc`，保留 `timestamp_monotonic_ns`。

off 默认兼容、加载原样、user 是 debug/raw 子集、debug 是 ready 后完整原始时间线，这些合同不能退回。

# 新窗口接手提示词：FastLLM 请求观测可靠性重构（2026-10-16）

你接手 `/mnt/nvme/LLM/0925` 中的 FastLLM 任务。

## 源码和分支

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 当前 HEAD：`4ce755fe`
- 基点：`eff034157332565b4a9e845159bd784b908a7b9f`
- 禁止修改 `fastllm/master`，禁止 reset/clean，禁止覆盖旧 build
  `/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`。

## 先读这些文件

1. `/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/AGENTS.md`
2. `AGENT_HANDOFF.md`
3. `CURRENT_STATE.md`
4. `TASK_STATUS.md`
5. `docs/request-observability-handoff-20261016.md`
6. `docs/request-observability-final-contract-20261016.md
- docs/request-observability-contract-20261016.md`
7. `docs/prefix-cache-three-tier-contract.md`
8. `docs/prefix-cache-logging.md`

## 当前真实目标

把现有请求事件/进度原型重构成可靠的、可选择的用户观测模式：

- `FASTLLM_OBSERVABILITY_MODE=off` 为默认，普通 FastLLM 终端行为不变；
- `user` 只显示公开 request id、缓存来源/有效复用、SSD 速度、预填充、首 token、输出、工具、完成和错误；
- `debug` 才显示 DFlash 接受率、scheduler、页池、ticket 和详细 SSD tracing；
- `server.log` 永远纯文本，终端颜色只是展示层。

## 当前原型的已知问题

- Python 把 `cached_input_tokens` 错称为 L1；不能直接相信现有 `l1_reused_tokens`。
- C++ 内部 `request=0` 没有稳定映射到公开 request id。
- C++、Python、旧 `[Decode]`、DFlash 输出混流，没有统一全局序号。
- L1/L2/L3 需要按来源段记录 `source_tier`、`promoted_to`、`effective_reused_tokens`，不能重复计数。
- SSD lookup/read/restore/promote 的真实耗时和速度需要在实际边界采集，未知值不能打印 0。

## 唯一实现顺序

1. 增加 `off/user/debug` 模式门，默认不启用新终端输出。
2. 建立公开 request id、原生 handle 映射、统一 `seq` 和单写入事件记录器。
3. 实现按缓存段的 L1/L2/L3/MISS 账本和 L2/L3→L1 提升语义。
4. 采集 SSD lookup/read/restore/promote 的真实耗时、MiB/s、tokens/s。
5. 合并为一条用户 progress，隐藏旧 Decode/DFlash/scheduler 到 debug/metrics。
6. 使用 ANSI 256 色分层展示：缓存同色系近似色，预填充/输出不同大类，警告橙色，错误红色。
7. T0 验证各层和混合分段，T1 压缩配置验证慢 SSD/恢复失败，再做一次最小实机验收。

## 构建和运行边界

- 构建目录只能在 `/mnt/nvme/LLM/0925/build`。
- 日志只能在 `/mnt/nvme/LLM/0925/logs`。
- 实机输入只能来自 `/mnt/nvme/LLM/0925/测试`，SSD 只能使用 `/mnt/nvme/LLM/0925/SSD`。
- 构建必须 `CMAKE_CUDA_ARCHITECTURES=75`、`make -j36 fastllm_tools`。
- 每次行动先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl`。
- 实机前先写 T0/T1 判定；禁止用 147456/256000 长跑定位。
- 任何新提交使用中文提交信息，保持拆分。

先完成文档读取和 `git status/diff --check`，再从第 1 步开始；不要重复已经通过的旧 smoke，除非新改动改变了对应路径。

## 新增不可违反约束（必须优先于旧提示）

- 原始加载/推理时间线先完整保存，user 模式不能先过滤再写日志。
- 加载阶段原样透传；ready 之后 user 只做原始事件投影，debug 显示完整原始底层数据。
- 真实 prefill/decode/output/SSD 速度必须来自原始事件，不能合并猜测。
- `tool_call` 必须在 `request_finished` 之前；发现 mismatch 时记录 mismatch，不隐藏。
- 先修 raw tee/状态机，再做任何颜色或用户摘要；完整合同见 `docs/request-observability-final-contract-20261016.md`。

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
