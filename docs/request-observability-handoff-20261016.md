# 请求观测交接（2026-10-17）

唯一方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)。当前未闭环16项的唯一计数见25节，最新B21恢复性能修复与证据见26节，B01/B02历史见22–24节。

最新实现/测试 `5e4b53c6`，固定build库SHA256 `a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`。B21生产抽取T0、构建和7168-token隔离GPU通过，不外推109568或4GB/s。读取侧、长上下文收益、其他合同项仍未闭环。

完整证据与原部署命令：`/mnt/nvme/LLM/0925/logs/ssd-publication-fix-20261017`。只启停自有隔离18080，已停止；用户8080/原SSD/r8日志未操作。动作先留痕，不重试旧性能或长跑，不自动启停用户服务。
