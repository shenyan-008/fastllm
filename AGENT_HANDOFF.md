# FastLLM 请求观测接手入口（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。

先读父级与本目录 `AGENTS.md`，再读唯一方案及 [`TASK_STATUS.md`](TASK_STATUS.md)、[交接状态](docs/request-observability-handoff-20261016.md)、[新窗口提示词](docs/request-observability-next-window-prompt-20261016.md) 和 `/mnt/nvme/LLM/0925/logs/actions.jsonl`；每次行动先实时留痕。

源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`；分支：`fix/pstate-accesslog-silent-20261015`。

- 产品实现：`22611e85`；测试：`561950d1`；此前回退点：`11aa3628`。最新交接提交以 `git log -1` 为准，不能把文档提交说成新增产品修复。
- 已完成：多模态追加图片 P0，含受控短跑与用户真实单图片请求的前置 L1 复用。
- 下一待办：原生推理速度的可靠计数、计时、callback/native 来源区分，尚未修复；其他实现及验收缺口见唯一方案第 11、14 节。
- 已取消：SSE 测速、reasoning/answer 分账；不再询问 A/B。
- 本轮只更新文档，没有新增产品修改、构建、推理请求或服务启停。

最新窗口优先项已改为 user 精简显示，颜色不动。源码与测试 WIP `2357cfbd`；新增 host/T0 18 项通过，旧 colorizer 测试 1 项失败后停止；未重建产品库、未做实机或启停用户服务。继续前先读唯一方案第 15 节，不能把本批当作已完成。

必须区分历史实测服务与当前服务现场：读唯一方案第 11 节最新带时间的现场快照，接手时再检查；不要自动运行旧 supervisor、重试旧性能门禁或更换用户 SSD。

完整原部署命令在唯一方案第 13 节；后续实施顺序在第 12 节，源码锚点与证据复用限制在第 14 节。其他入口只记录指针和状态，不另行定义方案。
