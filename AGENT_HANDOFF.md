## 权威修订：2026-10-16 请求观测当前状态

本节优先于本文件下方所有历史快照。当前源码 HEAD 以仓库实际 `git rev-parse HEAD` 为准；本次核对为 `412c9d49e1400a03b08e8df5eccd45f4530551d2`。off/user/debug 方案以 `docs/request-observability-final-contract-20261016.md` 和 `docs/request-observability-contract-20261016.md` 为唯一合同。

当前不是最终完成状态。已完成的是 raw/debug 事件原型、P-State 静默、颜色管线和多模态阶段事件；尚未完成的是可靠的 L1/L2 混合账本、候选层级诊断、多模态 L1 与 SSD key 一致性、客户端实际接收速度、思考 token 分账和完整 user 投影验收。

本次实测确认：纯文本 L1 页使用普通页键；多模态请求会使用 `qwen35-image-prefix-v1` 页键命名空间，而 SSD 前缀候选在图片 span 之前时仍可匹配纯文本 key。因此“同一对话加图后从 L1 变成 L3”是当前多模态 L1 页键与 SSD key 规则不一致造成的额外 SSD 恢复，不能解释为 L1/L2 忙碌。

# 当前接手入口（2026-10-16）

本页顶部和以下两份文件是当前唯一有效的接手入口：

- 当前交接：[`docs/request-observability-handoff-20261016.md`](docs/request-observability-handoff-20261016.md)
- 新窗口提示词：[`docs/request-observability-next-window-prompt-20261016.md`](docs/request-observability-next-window-prompt-20261016.md)
- 观测合同：[`docs/request-observability-final-contract-20261016.md
- docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)

当前源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
当前分支：`fix/pstate-accesslog-silent-20261015`
当前 HEAD：`4ce755fe`
基点：`eff034157332565b4a9e845159bd784b908a7b9f`

当前状态是“功能原型已提交、无损原始推理时间线和 user projection 待收口”。原始时间线是不可修改的事实源；加载阶段必须原样透传。P-State 静默、事件原型、请求 progress、
终端着色、SM75 构建、CPU HTTP 回归和短实机 smoke 已有证据；L1/L2/L3/SSD 的来源分段、
SSD 速度、公开 request id、统一序号和 user/debug 模式尚未完成，不能把现有 progress 字段当作产品事实。

下一步必须按顺序执行：

1. 实现 `FASTLLM_OBSERVABILITY_MODE=off|user|debug`，默认 `off`，不改变普通 FastLLM 终端。
2. 建立公开 request id、原生 handle 映射、统一事件序号和单写入通道。
3. 按缓存来源段记录 L1/L2/L3/MISS、提升目标、有效复用 token，禁止重复计数。
4. 在 SSD lookup/read/restore/promote 边界采集真实耗时和速度，未知值省略而不是打印 0。
5. 合并成一条用户 progress；旧 `[Decode]`、DFlash 接受率和 scheduler 统计只进 debug。
6. 通过 T0、压缩 T1 和一次最小实机验收后，才更新 256 色用户展示。

保护：不得修改 `fastllm/master`，不得 reset/clean，不得覆盖旧 build 或旧 SSD 缓存；所有行动先写
`/mnt/nvme/LLM/0925/logs/actions.jsonl`。

下方旧内容只保留作历史背景，不能覆盖本页当前状态。

---

# 当前接手入口（2026-10-11 r3）

当前唯一有效的三层缓存接手文档是
[docs/prefix-cache-three-tier-handoff-20261011-r3.md](docs/prefix-cache-three-tier-handoff-20261011-r3.md)，
新窗口提示词是
[docs/prefix-cache-three-tier-next-window-prompt-20261011.md](docs/prefix-cache-three-tier-next-window-prompt-20261011.md)。
本轮已经把当前工作区的产品修复、T1 夹具和接手文档合并到 `master`；旧 index 中的历史暂存内容和
evidence 删除标记没有整批提交。当前库核心三层 T1/T0 已有证据，但正式 T2 失败且真正 vLLM 式多并发仍未验证，
因此不能把项目写成最终完成。

下方这段是 2026-10-10 的历史快照（当时写着 T1 尚未启动），不能覆盖本页顶部的 2026-10-11 r3 状态；当前证据、失败历史和下一步以 r3 接手文档及其新窗口提示词为准。下文 2026-10-07/09 记录同样只作历史，不能当作三层合同的新库验收。

# fastllm/master 最终交接（2026-10-07）

唯一源码基准：`/mnt/nvme/LLM/0925/fastllm` 的 `master`。最终归档 HEAD `a05cb75b13a30eccedd2d798c2482f220107fb8a`；产品源码 HEAD `87e8516264abdb001df9110af3e467da67962d63`；产品修复提交 `87e85162`；父提交 `0b0a80bf`。全部本地分支 tip 均已合入 master，SSD、官方 GGUF、纯 TP、排空关闭、Flash-Next TP/PP/MTP/graph、草稿卡预留及批预填提交均在历史中。

当前库：`build-fastllm/tools/ftllm/libfastllm_tools.so`，SHA256 `7cc73ab5dc246f7bc0b6a32afa14522219cb3fd93a5aa48f7cb0bb074d081bf5`。严格 SM75、`-j36`、`UNIT_TEST=OFF` 构建通过，Built target、error=0。

必要验收全部完成：SSD 8192 压缩矩阵 33/33 通过；16K 最终矩阵通过，历史3.940秒 GPU 零利用窗口对应 CUDA 无 kernel gap 0.374055秒、含传输 gap 0.137072秒；TP4×PP2 默认和双 stage graph 各4个完整512输出均通过，当前库 SHA 前后一致，resource_errors 为空，cleanup 无残留。证据见 [MASTER-FINAL-ACCEPTANCE-20261007-r1.md](evidence/tp4-pp2-unification-20261006/MASTER-FINAL-ACCEPTANCE-20261007-r1.md)。

额外 UNIT_TEST 22项中18通过、4项失败已如实记录；显式批预填实验开关的多模态崩溃已修复，但重启首请求复用门禁仍未通过，默认开关保持关闭。256K由用户验收，本轮未运行。

用户目标：「SSD不应该影响缓存,不应该让用户干等」。本轮按“合并到 master、构建、验收完成后等待下一步”执行；没有删除任何分支、工作区、证据或保护资产。

# 2026-10-09 本地接手后的产品合同补充

本补充以当前用户实时指令为准；旧的 2026-10-07 验收记录不代表下面的三层合同已经实现。
完整方案见 `docs/prefix-cache-three-tier-implementation-plan-20261009.md`，合同见
`docs/prefix-cache-three-tier-contract.md`，交接见 `docs/prefix-cache-three-tier-handoff-20261009.md`。

- L1 GPU 和 L2 主机内存是互斥的运行时扩容：L1 有压力先把旧页迁移到 L2，L1+L2 都满才淘汰 L2 旧页。
- L2 被淘汰的页必须已有 SSD durable 副本；再次需要时 SSD 直接恢复到 L1，不经过 L2。
- SSD 只保存完整、连续、页对齐的输入前缀，不保存生成 token；临时 SSD I/O buffer 不属于 L2。
- 正常路径优先提升 D2H、哈希、打包、对象写入和提交的后台吞吐，目标是持久化延迟接近实时；容量错误是过载/故障/无安全回收页的兜底。
- SSD 配额满时按最早提交顺序 FIFO 淘汰安全可回收的存活检查点：追加 v4 `ERASE` 撤销可见性，之后由 Compact 按可达对象回收物理字节。不使用 TTL，也不永久保留最长检查点。
- 读写在途、引用保护和唯一可恢复副本必须跳过；`roots.live=0` 不能冒充物理空间已经释放。
- 本轮只落盘文档，未修改产品源码、未构建、未连接服务器；后续仍须先在本地完成全部源码变更，再统一同步服务器。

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
