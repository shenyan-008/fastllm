# FastLLM 请求观测交接入口（2026-10-17）

唯一方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。最新完成状态和完整证据在第 19 节；第 15–18 节是旧版本/失败历史，不能当作当前未完成状态。

源码与分支保持原目录和 `fix/pstate-accesslog-silent-20261015`。先读父级/源码 AGENTS.md、唯一方案、TASK_STATUS、handoff、next-window prompt 和流式定位 actions；每次动作先实时留痕，核对 Git 与现场，不覆盖用户改动。

- 核心实现/测试 `a43dd401`；显示去重 `e7e4d89d`；最新文档以 HEAD 为准。
- 人类可读 user 核心显示已实现，所有数值仍来自 debug/raw，原颜色不改；不再直接显示结构化调试字段。
- native committed计数、post-prefill单调窗口、prefill排除Vision及Python callback来源区分已实现，host/T0与短实测通过。
- 新库 SHA256 `8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`；33项host/T0，隔离5请求、原配置2请求均通过本批范围。
- 原配置 user server `372864` / colorizer `372865` 保留运行，8080、GPU0–4、原SSD/r8日志和818688池保持；只读快照接手再查。
- 多模态 P0 `22611e85` 保持；没有重跑无变化的P0矩阵。完整L2/压力/性能合同仍未完成；旧严格门禁仍失败。
- SSE测速和reasoning/answer分账取消。

完整直接 user 启动命令在第19节引用的 `core-readable-live/original-user-deployment/complete-direct-user-command.txt`：第13节原命令只改两个模式为user，其余原配置保留。
