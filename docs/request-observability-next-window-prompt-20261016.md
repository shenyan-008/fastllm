# 新窗口提示词

你接手 `/mnt/nvme/LLM/0925` 的 FastLLM 请求观测任务。

先读唯一权威方案：

`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md`

再读：`AGENTS.md`、`TASK_STATUS.md`、`docs/request-observability-handoff-20261016.md` 和 `/mnt/nvme/LLM/0925/logs/actions.jsonl`。

当前实现 checkpoint：`22611e85`；用户限定当前只处理多模态追加图片后前置文本 L1 错误退到 SSD 的 P0。

先读唯一方案第 11 节的真实停止状态：身份修复已构建，原 host/T0 通过，新增持久化往返探针首次编译失败、配置已修正但未重跑，图片实机验收未完成。不要将更长 SSD 补后段一概改为额外 prefill；不要重复旧性能失败路径。

build、SHA256、日志及后续最小验收以唯一方案第 11、12 节为准。禁止扩展速度、SSE 或 reasoning/answer 功能，禁止修改 `fastllm/master`、reset、clean、push 和长跑。
