# 请求观测交接（2026-10-17）

最新 user 精简显示 WIP 与失败停止状态以[唯一方案第 15 节](request-observability-contract-20261016.md#15-user-精简显示批次2026-10-17未验收失败即停)为准；本批未构建、未验收，恢复时先处理记录的旧测试断言。

唯一事实源：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。完整规则不在本文件重复定义。

源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`；分支：`fix/pstate-accesslog-silent-20261015`。

产品实现 `22611e85`，测试 `561950d1`，此前回退 checkpoint `11aa3628`；本轮最新文档提交用 `git log -1 --oneline` 读取。

已完成多模态 P0：追加图、重复图、换图均保留正确 L1；用户真实图片请求也证实 L1 39936、未命中2630、未发起SSD恢复。原生推理速度三项均未修复，不能把本批 host/T0 结果当作速度验证。

必读入口：父级/本目录 `AGENTS.md`、[AGENT_HANDOFF](../AGENT_HANDOFF.md)、[TASK_STATUS](../TASK_STATUS.md)、唯一方案、[新窗口提示词](request-observability-next-window-prompt-20261016.md)、`/mnt/nvme/LLM/0925/logs/actions.jsonl`。完成读取后先留痕执行 `git status --short --branch`、`git diff --check`、`git log -5 --oneline`。

服务与文件只读快照见唯一方案第 11 节，接手后重新检查。隔离验收服务已结束，用户也曾自行启动服务；不能据历史记录擅自停止/启动、推断当前正在运行或把磁盘库哈希当作历史进程映射。

下一步未完成工作与源码锚点在第 14 节；一次性最小实施/验收纪律在第 12 节；原部署命令在第 13 节。旧 supervisor 的 main 会重新跑 perf/seed，不得直接当成下一步命令。原 SSD 和 r8 日志必须保留。SSE 与 reasoning/answer 分账已取消。

本轮只有文档更新；没有构建、测试、模型推理、服务启停或缓存读写。所有行动均在 `logs/actions.jsonl` 实时记录。
