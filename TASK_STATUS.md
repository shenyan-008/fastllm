## 权威修订：2026-10-16 当前状态

本节覆盖下方旧状态清单；旧清单保留作历史，不得作为完成依据。

- 源码分支：`fix/pstate-accesslog-silent-20261015`；当前 HEAD 以仓库实际值为准，核对为 `412c9d49e1400a03b08e8df5eccd45f4530551d2`。
- 构建目录：`/mnt/nvme/LLM/0925/build/request-observability-20261016`。
- `FASTLLM_OBSERVABILITY_MODE=off` 必须保持原 FastLLM 行为、字段和顺序；默认关闭。
- `user` 必须是 debug/raw 的严格投影；`debug` 必须保留 ready 后完整 raw timeline；加载阶段三种模式均原样透传。
- 当前不能宣称 L1/L2/L3 用户数据已完成验收。

未完成门禁：

1. 为 L1/L2/L3/MISS 记录候选值、选中层、提升目标、有效 token，支持 L1 前段 + L2 后段而不重复计数。
2. 明确记录 `l2_query_status=ok|busy|disabled`、duplicate owner 和 first gap；不能把 L2 忙碌伪装成 MISS 或直接 SSD。
3. 修复多模态 L1 页键与 SSD key 命名空间不一致，使图片位于缓存前缀之后时可以复用前面的纯文本 L1 页，或明确记录不可复用原因。
4. 区分 native decode、Python callback 速率、请求总平均速率；在 HTTP/SSE 写出边界增加真实客户端接收速率，当前 52–99、24、73.98 不得标成同一种速度。
5. 增加真实 `reasoning_tokens`、`answer_tokens`、`total_output_tokens` 分账；当前 reasoning usage 默认 0，不能宣称已完成。
6. native 事件在产生时增加墙上 UTC 时间；不得由 colorizer 以到达时间伪造事件时间。
7. 完成 T0、压缩 T1 和一次最小实机验收后，重新构建指定 build 并更新证据。

# 任务状态：新窗口实现已追加，指定 build/user 模式待验收（2026-10-16）

## 最终合同

- [`docs/request-observability-final-contract-20261016.md`](docs/request-observability-final-contract-20261016.md)：raw timeline 不可过滤，加载阶段原样，user 只做投影，debug 保存原始底层数据。

## 已完成

- [x] 保留 P-State 两文件静默修复；成功本机 `/metrics` 轮询不污染 access-log。
- [x] 原生 request/cache/progress 事件原型、Python 请求 progress、终端着色器已提交。
- [x] CMake 增量构建显式打包 `request_progress.py` 和 `terminal_colorizer.py`。
- [x] 新增用户观测与三层缓存日志合同：`docs/request-observability-contract-20261016.md`。
- [x] SM75、`make -j36 fastllm_tools` 通过，构建错误为 0。
- [x] 单测、CPU HTTP 回归、短实机 smoke 通过；旧部署哈希未变。
- [x] 用户模式/ debug 模式/ 默认 off 的文档边界已写入合同和交接文档。

## 未完成，禁止提前宣称完成

- [x] 新窗口已追加 `FASTLLM_OBSERVABILITY_MODE=off|user|debug` 代码门；[ ] 指定 build 和运行行为尚未验收。
- [x] 新窗口已追加公开 request id 与原生 handle 映射；[ ] 尚未在指定 build/runtime 证实。
- [x] 新窗口已追加序号/用户过滤；[ ] stdout/stderr 和旧日志混入仍需现场审计。
- [x] 新窗口已追加缓存段 API；[ ] fallback 分支完整性和真实层级仍需 T0/T1 验证。
- [ ] 真实测量 SSD lookup/read/restore/promote 的耗时、MiB/s 和 tokens/s；未知字段不打印 0。
- [ ] 将 Python 的通用 `cached_input_tokens` 从 `l1_reused_tokens` 中纠正出来。
- [ ] 通过可靠性门后才启用用户级 L1/L2/L3/SSD 命中展示和 256 色细分。
- [ ] T0 覆盖 L1-only/L2-only/L3-only/L1+L2 分段/MISS/慢 SSD/恢复失败；再做压缩 T1 和一次最小实机验收。

## 保护边界

不得修改 `fastllm/master`，不得 reset/clean，不能覆盖
`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`，构建只进
`/mnt/nvme/LLM/0925/build`，日志只进 `/mnt/nvme/LLM/0925/logs`，实机输入只来自
`/mnt/nvme/LLM/0925/测试`，SSD 只使用 `/mnt/nvme/LLM/0925/SSD`。

## 实施进度追加（2026-10-16）

已实施并在指定 build 构建通过、尚未重启实机服务：

- [x] 多模态图片位于缓存前缀之后时，前置普通文本页面可继续使用纯文本 L1 key；图片页及之后保留多模态 key。
- [x] L2 查询记录 L1 resident、L2 host、combined、busy/disabled/incomplete、duplicate page 和 first gap；L2 合并长度不再冒充纯 L2 token 数。
- [x] native/Python raw event 增加事件产生时的 `timestamp_utc`，继续保留 monotonic timestamp。
- [x] user projection 放行 Vision lookup/hit/miss/restore/encode 真实事件。
- [x] 无 GPU 多模态 key probe 通过；terminal colorizer、request progress、P-State、prefix-cache host tests 通过。
- [x] 指定 build：SM75、`make -j36 fastllm_tools`、目标通过、error_count=0；最新库 SHA256 `6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`。

仍未完成、不得提前宣称完成：

- [ ] 重启服务后用真实图片请求验证 L1 前置复用、L2 分段字段和 Vision user projection。
- [ ] 在 HTTP/SSE 写出边界取得真实 server-side stream/client receive 速度；native 52–99、Python callback 约24、request total average 73.98 仍不是同一口径。
- [ ] 通过真实 reasoning/answer 边界取得 thinking tokens、answer tokens、total output tokens；当前 reasoning usage 默认 0 不可使用。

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
