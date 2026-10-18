# 请求观测交接（2026-10-18）

唯一权威方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)，**当前接续看 27.7 节**，计数 25 节，历史批次与证据 26 节。

最新提交 `4c2ce5fa`，库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`。

B21 性能：**10K 已达成**——128000-token 用户实测 `restore_tokens_s=10545.411`、总恢复 12.138 s、读取 5369.6 ms、发布 2905.3 ms（commit 895.5 ms）。原始 4269.352 的 2.47x。**B21 仍 P0**：用户最终要求 20K，需要总恢复 ≤6.40 s；剩余 读取 5.37 s / pre_publication 3.84 s / 发布 2.91 s。

2026-10-18 08:48 +08 快照：**8080 无监听、server/colorizer 已退出、GPU 全空、监控已退出**；原服务 320245 在 22:36 后消失，原因未采集。新窗口不得自动重启；部署/重启由用户决定。

证据：`logs/ssd-read-amp-t0-20261017T1145Z`（T0/strace/sweep）、`logs/user-deploy-monitor-20261017T2035Z…2205Z`（逐次部署与请求证据）、`logs/debug-user-deploy-20261016-r8.*`。完整直接 user 命令见唯一方案 27.3 及 `logs/user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt`。新窗口入口：[request-observability-next-window-prompt-20261018.md](request-observability-next-window-prompt-20261018.md)。
