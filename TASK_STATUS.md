# 当前请求观测状态（2026-10-18 11:00）

唯一方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。当前事实/接续见 **28 节**（本窗口回退与真实命中），计数见 25 节，历史批次见 26 节，10K 演进见 27.7。新窗口提示词：[docs/request-observability-next-window-prompt-20261018b.md](docs/request-observability-next-window-prompt-20261018b.md)。

| 工作项 | 当前状态 |
| --- | --- |
| B01、B02核心 | 22611e85/f5d11ca4已修；B02原配置第二→第三时序仍未闭环 |
| B21 SSD→L1 读取 | 部署库 `ac98f7b3`：真实 L3 命中 90112 token，read 3767.888 ms（782.171 MiB/s） |
| B21 L1 发布 | 同次命中 l1_publication 1920.651 ms；commit 637.424（prepare 467.601、alloc 139.668） |
| B21 整体性能 | **10K 已达成**（最近真实命中 10565.992 tokens/s、总恢复 8528.494 ms）；20K 需 ≤6.40 s，未达成 |
| 候选优化 | `bfc5a01b`（读取 2.2x、H2D 分段/直拷、发布并行）**已回退**；补丁 `logs/t0-window-20261018/rollback-bfc5a01b.patch`，是否重试由用户决定 |
| 当前未闭环 | **16项：确认10、待核查5、性能门禁1** |
| user/debug | 严格同源子集，颜色未动，其他残余项看25节 |
| 旧严格性能门禁 | +0.734%失败，未重试/放宽 |
| SSE测速、思考/回答分账 | 已取消 |

最新提交 `4c2ce5fa`（HEAD `1967522f` docs-only）；无代码改动，本窗口交接文档有未提交更新；库 SHA256 `ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4`（回退后重建，逐字节一致）。

2026-10-18 11:00 +08 现场：8080 LISTEN，server pid 88386（旧库）；监控 pid 91713（约 11:15 到期）；GPU0–4 已加载。**不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令；一次指令只做一次。
