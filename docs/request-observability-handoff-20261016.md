# 请求观测交接

唯一权威方案、实施计划和验收门禁：

[`docs/request-observability-contract-20261016.md`](request-observability-contract-20261016.md)

当前 checkpoint：

- 源码 checkpoint：`1c137a7a`
- 文档 checkpoint：`fac3fd3e`
- build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`
- 动态库 SHA256：`6a972472dc84906844b0a50a503165c7b5c64d7159e2eb7e5db09f64d18c14a8`

已实现：多模态前置 L1 key、L1/L2 分段和状态、UTC 事件时间、Vision user 投影。

未完成：SSE 写出边界速度、reasoning/answer token 分账、新库重启后的最小实机验收。

新窗口必须先读取唯一权威方案和 `actions.jsonl`；不要重复旧 smoke，不要重启当前旧服务，不要扩展无关功能。
