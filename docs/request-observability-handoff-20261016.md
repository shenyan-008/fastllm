# 请求观测交接（2026-10-17）

唯一权威方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。本文件只保留状态与指针，不另行定义方案。

当前源码和分支见方案第 11 节；最新 user 批次见第 16 节，历史失败见第 15 节，完整原命令见第 13 节。

- user 实现/关联测试 `2357cfbd`，断言修正 `b782b26e`；27 项 host/T0 全绿。
- 新库已按 SM75、make -j36 构建；原命令 debug 下两个真实短请求均 HTTP 200，32 token；同源 user 投影检查通过，颜色不动。
- 新库 SHA256 `3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`，实际加载 maps/inode 已证实。
- 本批结束原命令 debug 服务 PID `310801` / `310802` 保留运行；没有停止此前服务，没有换 SSD/r8 路径/GPU/端口/容量。
- 未跑独立 native user GPU 服务，未修 native 速度，未完成全合同；旧严格性能门禁仍失败。SSE 与 reasoning/answer 分账仍取消。

接手先读父级/源码 AGENTS.md、唯一方案、AGENT_HANDOFF、TASK_STATUS、next-window prompt 与流式定位的 actions。每次行动先实时留痕，核对当前 Git 和真实服务现场；无源码变化不重复构建或 P0 验收。
