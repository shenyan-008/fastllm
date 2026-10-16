# 新窗口提示词

你接手 `/mnt/nvme/LLM/0925` 的 FastLLM 请求观测任务。

先读唯一权威方案：

`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md`

再读：`AGENTS.md`、`TASK_STATUS.md`、`docs/request-observability-handoff-20261016.md` 和 `/mnt/nvme/LLM/0925/logs/actions.jsonl`。

当前源码 checkpoint：`1c137a7a`；文档 checkpoint：`fac3fd3e`；build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256：`6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`。

用户已选择服务器 SSE 写出边界作为输出速度口径。reasoning token 口径尚未选择；必须先询问用户原生 token-ID 分账还是 `reasoning_content` 文本重新 tokenize，未选择就停止。

选择后，把 SSE 边界速度和 reasoning/answer 分账作为一批最小改动实现；一次性完成 host tests、T0、压缩 T1 和最小图片实机验收；阶段汇报并提交中文 Git checkpoint。禁止拆分可合并的改动/验收，禁止重试预见性失败，禁止修改 `fastllm/master`、reset、clean、push、长跑和无关扩展。
