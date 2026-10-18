# 请求观测交接入口（2026-10-18）

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。**当前接续看 28 节（2026-10-18 回退与真实命中），未闭环计数看 25 节，历史批次看 26 节，10K 演进看 27.7。**

- 源码/分支：本目录，`fix/pstate-accesslog-silent-20261015`，HEAD `4c2ce5fa`；无代码改动，交接文档有未提交更新；本批提交 `6aaaa367`→`4c2ce5fa`（记录级预取、预取流水线、发布写时复制、发布七段计时、commit 键压缩），文档提交见最新 HEAD。
- B21 性能：**10K 已达成**——128000-token 用户实测 `restore_tokens_s=10545.411`、总恢复 12.138 s（原始 4269.352 的 2.47x）。**B21 不关闭**：用户最终要求 20K，需要总恢复 ≤6.40 s；当前分段 读取 5.37 s / pre_publication 3.84 s / 发布 2.91 s。
- 未闭环仍 16 项（确认10、待核查5、性能门禁1）；B01/B02 核心已修范围保持，其他完整矩阵未因本次提速自动通过。
- 固定 build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（v9，10K 版本）。
- **2026-10-18 08:48 +08 快照：8080 无监听，server/colorizer 已退出，GPU0–9 显存 0，监控 324148 已退出。** 原 user 服务 320245 在 22:36 后不再存在，原因未采集；新窗口不得自动重启，部署/重启由用户决定。
- 原完整直接 user 命令在唯一方案 27.3 及 `logs/user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt`；不换 SSD/日志/端口/GPU，不加 T1 限制，不替换包装脚本。
- 证据：`logs/ssd-read-amp-t0-20261017T1145Z`（T0/strace/sweep/报告）、`logs/user-deploy-monitor-20261017T2035Z…2205Z`（逐次部署边界/样本/publish-t0/ready 收据）、`logs/debug-user-deploy-20261016-r8.*`（原始时间线）。
- 回退点：`checkpoint/pre-b21-t0-20261017T1144Z`（优化前）、`checkpoint/b21-10k-20261017T2230Z`（10K 版本）。未 push。
- 新窗口复制入口：[docs/request-observability-next-window-prompt-20261018.md](docs/request-observability-next-window-prompt-20261018.md)。先记录 actions 再读取/命令；不把后台采样当 AI 实时分析，不重发长请求定位，不降低校验或性能标准。

## 【2026-10-18 11:00 +08 B21 回退窗口交接】

### 现场（写文档时点）

- 源码：HEAD `1967522f`（docs-only；代码 `4c2ce5fa`），工作区**干净**；分支 `fix/pstate-accesslog-silent-20261015`。
- 库：`ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（回退源码重建，逐字节一致）。
- 服务：8080 LISTEN，pid 88386（旧库）；监控 pid 91713（2 s，run `logs/user-deploy-monitor-20261018T1015Z`，约 11:15 到期）。
- 候选库 `bfc5a01b` 已回退；全部改动在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`。

### 本窗口做了什么

候选 `bfc5a01b`（读取单次拷贝 + block JSON parse-once + state-refs 与预取重叠 + native H2D 分段 + 零初始化移除 + 同构布局直拷 + Record 按 pool 并行 + adopt 按 manager 批量）。T0：读取 478.2 → 203.4/217.0 ms（约 2.2x），摘要与哈希字节完全一致；hostlimit、direct-publish PASS。commit key 复用试过无收益已回退。

用户 10:2x 要求立刻回退；已回到 `4c2ce5fa` + `ac98f7b3`。回退原因不是已证实的代码回归：候选库首条请求（91808 token）MISS 的取证显示，lookup 只看 token/media 前缀，v9 的 128000 检查点比它长、91776 是另一段；且候选库写出的 90112 检查点被回退后的旧库直接命中，说明写路径/身份键兼容。详细取证见 contract 第 28 节。

### 回退后的真实命中（旧库）

`…2999df08…`，92534 token，L3→L1 90112：read 3767.888 ms（782.171 MiB/s）、import 4758.969（pre_pub 2824.366 + l1_pub 1920.651）、total 8528.494 ms、restore_tokens_s 10565.992、payload 3090294253 B；publish identities 176.951 / lease 206.305 / callback 401.966 / adopt 347.094 / commit 637.424。

### 接手第一步

1. 读 `docs/request-observability-contract-20261016.md` 第 28 节 + `EXPERIENCE.md` 末尾 2026-10-18 的 8 条 + `docs/request-observability-next-window-prompt-20261018b.md`。
2. **不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令。
3. 是否重试候选由用户决定；重试时先后台构建、跑 read-amp T0（摘要/哈希字节一致）+ hostlimit + direct-publish，再由用户下令部署一次，并用“同前缀且长度 ≥ 检查点”的请求验证命中。
