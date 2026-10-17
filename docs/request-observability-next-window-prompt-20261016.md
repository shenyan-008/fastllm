# 新窗口提示词

你接手 `/mnt/nvme/LLM/0925` 的 FastLLM 请求观测任务。

先读唯一权威方案：

`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md`

再读：`AGENTS.md`、`TASK_STATUS.md`、`docs/request-observability-handoff-20261016.md` 和 `/mnt/nvme/LLM/0925/logs/actions.jsonl`。

当前实现 checkpoint：`22611e85`；用户限定当前只处理多模态追加图片后前置文本 L1 错误退到 SSD 的 P0。

先读唯一方案第 11 节的最新证据：原目录构建、往返 T0、debug 最小实机已通过；追加图片/重复图片/换图分别 L1 3072/4096/3072，均未重复发起 SSD 恢复。隔离服务已停止，零性能损失尚未证明。不要重复已完成路径，不要将更长 SSD 补后段一概改为额外 prefill，不要重复旧性能失败路径。

build、SHA256、日志及后续最小验收以唯一方案第 11、12 节为准。禁止扩展速度、SSE 或 reasoning/answer 功能，禁止修改 `fastllm/master`、reset、clean、push 和长跑。
