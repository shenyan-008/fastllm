# 请求观测交接（2026-10-18 11:00）

唯一权威方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)，**当前接续看 28 节**（本窗口回退与真实命中），计数 25 节，历史批次 26 节，10K 演进 27.7 节。

当前状态：源码 `4c2ce5fa`（HEAD `1967522f` docs-only），无代码改动，本窗口交接文档有未提交更新；库 `ac98f7b3…c73d4`；服务 8080 pid 88386；监控 pid 91713（约 11:15 到期）。

B21：**10K 已达成**（最近真实 L3 命中 90112 token：10565.992 tokens/s、总恢复 8528.494 ms、read 3767.888 ms / 782.171 MiB/s）。**20K 未达成**，需总恢复 ≤6.40 s；预算 读取 5.37→2.5 / pre_publication 3.84→2.0 / 发布 2.91→1.5。

候选库 `bfc5a01b` 已按用户指令回退；5 个文件改动在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`。回退原因与 MISS 取证见 28.3：lookup 只看 token/media 前缀；v9 检查点 128000+ 比首条请求 91808 长；91776 是另一段；候选库写出的 90112 被旧库命中，说明写路径兼容。

**不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令。新窗口入口：[request-observability-next-window-prompt-20261018b.md](request-observability-next-window-prompt-20261018b.md)。经验教训：`/mnt/nvme/LLM/0925/EXPERIENCE.md` 末尾 2026-10-18 的 8 条。
