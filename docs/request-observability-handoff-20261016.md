## 权威修订：当前交接状态

本节优先于本文件下方历史交接内容。off/user/debug 方案不是已验收成品，而是已构建、已实测并暴露出可靠性缺口的原型。

当前实测的关键事实：

- 长等待图片请求的 `L3=31360` 不是已证实的 L1/L2 忙碌；原始事件只证明 SSD 被选中。
- 多模态请求的 GPU 页键使用 `qwen35-image-prefix-v1`，纯文本 L1 页使用另一命名空间；SSD key 对图片 span 在候选长度之后的情况仍可匹配，因此同一文本前缀可能出现 L1 不命中、L3 命中的组合。
- 当前 raw 日志没有客户端实际接收速度；native 52–99、Python callback 约24、request finished 的 73.98 是不同口径。
- 当前没有真实思考 token 分账；`reasoning_tokens` 默认值不能使用。
- 当前 L2 观测未拆分 L1 resident、L2 host、combined 和 promoted 数量。

下一步必须先修正这些口径，再做 build/T0/T1/最小实机验收；不能只增加颜色或摘要来掩盖缺失数据。

# 请求观测可靠性重构交接（2026-10-16）

## 当前身份

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 基点：`eff034157332565b4a9e845159bd784b908a7b9f`
- HEAD：`4ce755fe`
- 工作区：最后核对为干净；未推送，未修改 `fastllm/master`。

## 已提交内容

1. `26b559b5d2cbd102036e6d85ac407294f3bdf32`：原生 request/cache/progress 事件原型。
2. `74738a0c8911d7605bda5ad839e0561f0768af54`：Python 请求级 progress/lifecycle 原型。
3. `bde0fb41fe63a3903b5d76771dbab2ad8f7b679e`：终端着色和 P-State 轮询 access-log 静默。
4. `790a4ccb393a145092e69250bd9b87f1ce17dde7`：Python 模块增量打包和 Ctrl-C 收尾。
5. `4308753214eb8f756c85140c2d905764692c74dd`：用户观测与三层缓存日志合同及文档交接。
6. `d91adab57c930271bea9381c0eb297e9f069bb7d`（父提交）：重构原生请求观测与缓存账本。
7. `052b954e74bcd470ba8465ee73d3b85860f471f2`（当前 HEAD）：完善 Python 用户观测与终端展示。

## 构建和证据

- 新 build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`。
- CMake：`CMAKE_CUDA_ARCHITECTURES=75`。
- 构建：`make -j36 fastllm_tools`，目标通过，错误计数为 0。
- 动态库：`tools/ftllm/libfastllm_tools.so`，SHA256
  `a4fbc9a31f0168c6c86531be6b09f092b1601603f5023858fa5e30ea779f842b`。
- 单测、CPU HTTP P-State 回归和短实机 smoke 已通过。
- 短实机证据目录：`/mnt/nvme/LLM/0925/logs/t1-color-progress-20261016`。
- 最小实机请求：输入来自 `/mnt/nvme/LLM/0925/测试/prompt.txt`，GB18030，字节范围 `0:32768`，切片 SHA256
  `16d81f271aee4b831774bd315fb59a04017625d576630aa535ffba06a1fd4dc9`。
- `server.log` 的 ANSI 数量为 0，终端转录观察到 ANSI；旧部署逐项哈希保持不变。
- 最后一次收尾检查：8080 已释放，GPU 显存为 0；没有留下新服务。

## 当前真实状态

新窗口已经追加了原生账本和 Python user/debug 实现，但指定 build 和 user 模式仍未完成验收；当前状态是“代码已追加、raw timeline/user projection 待收口和验证”，不是“用户观测已完成”：

- Python 当前把通用 `cached_input_tokens` 误放在 `l1_reused_tokens` 名下，不能证明 L1。
- 原生 handle 与公开 request id 尚未稳定关联。
- C++、Python、旧 `[Decode]`、DFlash 输出没有统一序号和单写入通道，显示顺序不具备语义保证。
- L1/L2/L3 需要按来源段记录 `source_tier`、`promoted_to`、`effective_reused_tokens`，不能重复计数。
- SSD lookup/read/restore/promote 真实耗时和速度还没有形成可靠的用户字段。
- 用户/debug 模式门代码已追加，但 raw timeline 与 user projection 尚未收口；当前颜色和 progress 仍属于未验收原型。

唯一合同见 [`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。
三层存储合同见 [`prefix-cache-three-tier-contract.md`](prefix-cache-three-tier-contract.md)。

## 下一步唯一顺序

1. 在 `/mnt/nvme/LLM/0925/build/request-observability-20261016` 用当前 HEAD 重新配置并构建，保存原始日志和产物哈希。
2. 运行 `FASTLLM_OBSERVABILITY_MODE=off` 的回归，确认默认终端没有新用户事件。
3. 运行 `FASTLLM_OBSERVABILITY_MODE=user`，确认只剩用户事件、缓存颜色和纯文本 server.log。
4. 修正审计发现的缓存 fallback/event 缺口后，再做 T0/T1 和一次最小实机验收。

其后唯一顺序：

5. 保持 `FASTLLM_OBSERVABILITY_MODE=off|user|debug` 三态合同。
2. 建立公开 request id、原生 handle 映射、全局 `seq` 和单写入事件记录器。
3. 按缓存段实现 L1/L2/L3/MISS 的来源、提升目标和有效复用 token。
4. 采集 SSD lookup/read/restore/promote 的真实计时、MiB/s 和 tokens/s；未知字段省略。
5. 统一一条用户 progress，隐藏旧 Decode、DFlash 和 scheduler 细节到 debug/metrics。
6. 更新 256 色层级；颜色只做展示，不能承担语义。
7. T0 覆盖各缓存层和混合分段；T1 压缩配置覆盖慢 SSD/恢复失败；最后做一次最小实机验收。

## 强制边界

- 不要修改 `fastllm/master`。
- 不要 `reset`、`clean` 或覆盖 `/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`。
- 构建只写 `/mnt/nvme/LLM/0925/build`，日志只写 `/mnt/nvme/LLM/0925/logs`。
- 实机输入只来自 `/mnt/nvme/LLM/0925/测试`，SSD 只使用 `/mnt/nvme/LLM/0925/SSD`。
- 任何行动先写 `logs/actions.jsonl`；实机前必须先写 T0/T1 判定。
- 禁止为定位直接跑 147456/256000 长跑。

## 实施进度追加（2026-10-16）

源码已追加多模态前缀 key 修复、L1/L2 分段账本与候选状态、UTC 事件时间和 user Vision allowlist；指定 build 已按 SM75/`-j36` 构建通过，最新动态库 SHA256 为 `6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`。当前正在运行的旧服务没有重启，因此这些修复尚未进入用户实测。

下一步必须先重启新库做最小图片验收，核对：前置纯文本 L1、图片后的多模态页、L2 host/promoted 分段、`cache_candidates` debug 字段、UTC 时间和 user Vision 事件。客户端实际接收速率与 reasoning/answer token 分账仍是未完成门禁。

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
