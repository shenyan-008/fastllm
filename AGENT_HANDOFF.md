# 请求观测交接入口（2026-10-18）

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。**当前接续看 27.7 节（B21 突破 10K），未闭环计数看 25 节，历史批次看 26 节。**

- 源码/分支：本目录，`fix/pstate-accesslog-silent-20261015`，HEAD `4c2ce5fa`，工作区干净；本批提交 `6aaaa367`→`4c2ce5fa`（记录级预取、预取流水线、发布写时复制、发布七段计时、commit 键压缩），文档提交见最新 HEAD。
- B21 性能：**10K 已达成**——128000-token 用户实测 `restore_tokens_s=10545.411`、总恢复 12.138 s（原始 4269.352 的 2.47x）。**B21 不关闭**：用户最终要求 20K，需要总恢复 ≤6.40 s；当前分段 读取 5.37 s / pre_publication 3.84 s / 发布 2.91 s。
- 未闭环仍 16 项（确认10、待核查5、性能门禁1）；B01/B02 核心已修范围保持，其他完整矩阵未因本次提速自动通过。
- 固定 build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（v9，10K 版本）。
- **2026-10-18 08:48 +08 快照：8080 无监听，server/colorizer 已退出，GPU0–9 显存 0，监控 324148 已退出。** 原 user 服务 320245 在 22:36 后不再存在，原因未采集；新窗口不得自动重启，部署/重启由用户决定。
- 原完整直接 user 命令在唯一方案 27.3 及 `logs/user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt`；不换 SSD/日志/端口/GPU，不加 T1 限制，不替换包装脚本。
- 证据：`logs/ssd-read-amp-t0-20261017T1145Z`（T0/strace/sweep/报告）、`logs/user-deploy-monitor-20261017T2035Z…2205Z`（逐次部署边界/样本/publish-t0/ready 收据）、`logs/debug-user-deploy-20261016-r8.*`（原始时间线）。
- 回退点：`checkpoint/pre-b21-t0-20261017T1144Z`（优化前）、`checkpoint/b21-10k-20261017T2230Z`（10K 版本）。未 push。
- 新窗口复制入口：[docs/request-observability-next-window-prompt-20261018.md](docs/request-observability-next-window-prompt-20261018.md)。先记录 actions 再读取/命令；不把后台采样当 AI 实时分析，不重发长请求定位，不降低校验或性能标准。
