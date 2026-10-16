# 新窗口提示词

你接手 `/mnt/nvme/LLM/0925` 的 FastLLM 请求观测任务。

先读唯一权威方案：

`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md`

再读：`AGENTS.md`、`TASK_STATUS.md`、`docs/request-observability-handoff-20261016.md` 和 `/mnt/nvme/LLM/0925/logs/actions.jsonl`。

当前源码 checkpoint：`1c137a7a`；文档合并 checkpoint：`a4bf096f`；build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256：`6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`。

用户最新功能范围和速度定义以唯一方案第 8、9 节为准。不要再问 reasoning token A/B 选择，不要继续 SSE 测速。当前任务停在原生进度统计位置和 Python decode 别名缺口，尚未修复，尚无新构建或服务重启。

后续实施与一次性验收矩阵按唯一方案第 12 节执行。禁止拆分可合并的改动/验收，禁止重试预见性失败，禁止修改 `fastllm/master`、reset、clean、push、长跑和无关扩展。
