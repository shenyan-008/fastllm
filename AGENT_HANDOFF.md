# FastLLM 请求观测接手入口（2026-10-17）

最新接续先读[唯一方案第 18 节](docs/request-observability-contract-20261016.md)：用户拒绝结构化调试行，要求人类友好的核心显示；该 formatter 未实现。`965e48ea` 仅未接入原生计量头文件草稿，源码定位断言失败后停止，未构建/测试/启停服务。此前投影机制通过不能写成可读性通过；本批只读看到用户 PID330941/330942，旧 PID 只作历史。

唯一权威方案与最新证据：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)，当前实际 user 服务批次见第 17 节，构建见第 16 节，历史失败见第 15 节，完整原部署命令见第 13 节。

源码 `/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`，分支 `fix/pstate-accesslog-silent-20261015`。

- user 精简投影实现/关联测试：`2357cfbd`；旧断言修正：`b782b26e`；最新文档提交以 Git HEAD 为准。
- 用户要求 user 是 debug/raw 的精简显示子集，现有颜色不动。本批已构建，27 项 host/T0 全通过；新库真实 debug 请求两次 HTTP 200，各输出 32 token，同源 raw 的 user 投影检查通过。
- 新库 SHA256：`3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`；真实加载 maps/inode 证据见第 16 节。
- 原命令 debug 服务 PID `310801`、colorizer `310802` 在本批结束时保留运行，8080、GPU 0–4、原 SSD/r8 日志和 818688-token 容量保持。接手再查现场，不能据历史快照自动启停。
- 已实际启动原生 user 环境 GPU 服务，普通/流式均 HTTP 200，真实终端捕获与同源投影逐字一致；native 速度未修复，完整缓存矩阵/性能合同未验收。
- 多模态 P0 `22611e85` 与此前验收继续有效，没有重复无变化的图片验收。
- SSE 测速、reasoning/answer 分账仍取消；旧严格性能门禁仍失败，未重试或放宽。

先读父级/源码 AGENTS.md、唯一方案、TASK_STATUS、handoff、next-window prompt 和流式定位的 actions。所有行动先实时落盘；先核对 Git，不覆盖用户改动。没有新源码不重复构建或实测，后续范围以新用户指令为准。
