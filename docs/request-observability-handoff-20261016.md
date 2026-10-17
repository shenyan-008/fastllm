# 请求观测交接（2026-10-17）

最新接续先读[唯一方案第 18 节](request-observability-contract-20261016.md)：用户拒绝结构化调试行，要求人类友好的核心显示；该 formatter 未实现。`965e48ea` 仅未接入原生计量头文件草稿，源码定位断言失败后停止，未构建/测试/启停服务。此前投影机制通过不能写成可读性通过；本批只读看到用户 PID330941/330942，旧 PID 只作历史。

唯一权威方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。本文件只保留状态与指针，不另行定义方案。

当前源码和分支见方案第 11 节；最新实际 user 服务批次见第 17 节，构建见第 16 节，历史失败见第 15 节，完整原命令见第 13 节。

- user 实现/关联测试 `2357cfbd`，断言修正 `b782b26e`；27 项 host/T0 全绿。
- 新库已按 SM75、make -j36 构建；原命令 debug 下两个真实短请求均 HTTP 200，32 token；同源 user 投影检查通过，颜色不动。
- 新库 SHA256 `3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`，实际加载 maps/inode 已证实。
- 用户新授权后，主动 SIGTERM 旧 debug `310801`，正常 drain；现 user 服务 `319645` / `319646` 保留运行。只改两个模式参数，SSD/r8 路径/GPU/端口/容量保留。
- 独立原生 user GPU 服务及实际终端验证已通过（第 17 节）；native 速度、全合同仍未完成，旧严格性能门禁仍失败。SSE 与 reasoning/answer 分账仍取消。

接手先读父级/源码 AGENTS.md、唯一方案、AGENT_HANDOFF、TASK_STATUS、next-window prompt 与流式定位的 actions。每次行动先实时留痕，核对当前 Git 和真实服务现场；无源码变化不重复构建或 P0 验收。
