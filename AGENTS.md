# 项目技能

## Skills

### Available skills

- git-commit-zh-split: 当用户要求提交代码、整理提交、准备 commit、拆分 commit、push，或指定提交与推送规范时使用。默认使用中文提交信息，将差异较大的改动拆分为多个提交；推送前先执行 fetch、stash、rebase、stash pop，再 push。 (file: /home/tf/codexworkspace/fastllm3/fastllm/.codex/skills/git-commit-zh-split/SKILL.md)
- fastllm-triton-ops: 当需要在 FastLLM CUDA 后端添加、扩展、调试、验证或测速 Triton 生成的算子时使用，覆盖 Python 编译服务、cubin 缓存、C++ fallback 接入和验证流程。 (file: /root/github/newgit2/fastllm/.codex/skills/fastllm-triton-ops/SKILL.md)

### How to use skills

- Discovery: 上面列出的 skill 是当前仓库可用的项目级 skill。
- Trigger rules: 当用户直接提到 skill 名称，或请求明显匹配 skill 描述时，必须使用对应 skill。
- Missing/blocked: 如果 skill 文件缺失或无法读取，简短说明后继续采用最佳替代方案。
- Context hygiene: 先读 `SKILL.md`，只在需要时再加载更多上下文。

## 构建 / 编译（强制，用户 2026-09-28 指定）

- 构建/编译必须使用 **36 线程**（`-j36`），必须把 CPU 完全利用满。
- **只需要 SM75**：必须显式设置 `-DCMAKE_CUDA_ARCHITECTURES=75`。
  （实测：不设置时 CMake 会为全部架构生成 CUDA 代码，编译极慢；设置后 `CMakeCache.txt` 应为 `CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`。）
- 标准命令：
  ```bash
  cd <build-dir>
  cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..   # 其余选项沿用既有 CMakeCache
  make -j36 fastllm_tools
  ```
- 校验：日志 `[100%] Built target fastllm_tools`、`grep -ci 'error:' <log>` = 0；编译期应有数十个编译子进程（`ps -eo comm | grep -cE '^(cc1plus|nvcc|ciccu|cicc)$'`），若接近 1 说明没吃满线程。
- 同一 build 目录同一时刻只允许一个构建；起构建前先查是否已有 make 在跑。

## 跑前判定（强制，用户 2026-10-03 指定）

- **任何实机跑之前，必须先判定"本次要验证的东西能否提前复现"**；判定结论与依据必须写在当轮汇报里。
- **能提前复现的，必须用提前复现**：T0 = store 级探针（无 GPU、秒级，见 `evidence/tools/`）；T1 = 压缩配置短跑（`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB` 压小 ⇒ 死点 token = 设定 MiB × 512，配合 `FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL` 与 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB`，1~2 分钟）。
- **禁止**为了调试/定位/回归去跑 147456 / 256000 这类长跑（浪费机时与电）。
- 长跑（真实配置完整跑）**只允许用于最终验收，且只允许一次**；若验收失败，先回 T0/T1 复现定位，不许直接再跑一次长跑。
- 详细配方与来历见 `/mnt/nvme/LLM/0925/EXPERIENCE.md`（`死点可前移公式` / `死点压缩配方` / `分层测试策略`）。
## 请求观测最终合同（强制）

当前 FastLLM 请求观测必须遵守：

- `FASTLLM_OBSERVABILITY_MODE=off` 为默认，保持既有 FastLLM 行为、字段和输出顺序；运行时终端/日志文案统一使用英文，用户输入和模型对话模板不翻译。
- `user` 是基于 raw/debug 原始时间线的显示投影，只提取真实缓存来源/命中 token、SSD 速度、预填充、解码/输出、工具、完成和错误数据并着色；不得自行推算、合并或伪造数值。
- `debug` 必须保存并显示完整原始底层时间线，用于后续所有问题排查；原始事件不得被 user 过滤器提前删除、重排或改写。
- `debug` 只从 `INFO:     Uvicorn running on ...` 行之后启用推理诊断；该行之前的模型加载、warmup、DFlash、KV、Prefix/SSD 和启动日志必须原样透传且不着色。
- 加载阶段（模型、GPU、warmup、DFlash、KV、Prefix/SSD 初始化）在所有模式下原样透传；只在 ready 后生成 user 推理投影。
- raw 事件必须保留 `seq`、单调时间、source、public request id、native handle（如有）和原始字段。
- L1/L2/L3/MISS 必须显示真实来源、提升目标、有效复用 token；同一 token 不得重复计数；SSD 必须记录真实 lookup/read/restore/promote 耗时和速度。
- prefill、native decode、API output、DFlash 和 scheduler 数据必须分开标注来源；tool_call 必须先于 request_finished。
- 终端只改变颜色，`server.log`/raw 日志不得写入 ANSI。
- 所有 FastLLM 运行时终端和日志文案必须为英文；中文只允许作为用户输入、模型输出或对话模板数据。

完整合同：`docs/request-observability-final-contract-20261016.md`。

## 当前修订：多模态、缓存账本和速度口径（2026-10-16）

以下规则是当前用户修正后的强制合同，覆盖旧原型中的含糊说法：

- `off` 默认关闭，保持原 FastLLM 行为、字段和顺序；不得因观测功能改变加载或推理。
- `user` 是 debug/raw 的严格投影；`debug` 保存 ready 之后完整 raw timeline；加载阶段三态均原样透传。
- L2 是 L1 的容量扩展。L1 前段 + L2 后段必须按来源段记录；`combined_local_tokens` 不能冒充 `l2_host_tokens`，提升到 L1 不能重复计数。
- L2 查询必须记录 `ok|busy|disabled`、duplicate owner 和 first gap；try-lock 返回 0 不能被解释为真实未命中。
- 多模态 L1 页键与纯文本 L1 页键当前存在 namespace 差异；SSD 候选可能仍匹配图片 span 之前的纯文本前缀。修复前不得把 L3 选择解释为 L1/L2 忙碌，必须记录 key namespace 和选择原因。
- native decode、Python callback、请求总平均和 HTTP/SSE 实际发送速度必须分开；当前 52–99、约24、73.98 不能标为同一种“用户输出速度”。
- 思考 token、回答 token、总输出 token必须有真实分段来源；当前 `reasoning_tokens=0` 不是已测量事实，不能显示为真实思考 token数。
- native 事件要在产生时记录墙上 UTC 时间，同时保留 monotonic 时间；colorizer 不得用到达时间冒充事件时间。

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
