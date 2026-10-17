# 请求观测交接入口（2026-10-17）

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。当前计数见25节，最新SSD恢复性能修复与证据见26节；历史B01/B02见22–24节。

- 分支：`fix/pstate-accesslog-silent-20261015`。最新实现/测试 `5e4b53c6`；B02修复 `f5d11ca4` 保持。文档checkpoint以HEAD为准。
- 当前未闭环16项：确认10、待核查5、性能门禁1。B21只完成发布重复扫描修复、T0、构建和7168-token隔离GPU，用户109568-token收益及读取瓶颈尚未闭环。
- 固定build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`；库SHA256 `a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`。
- 完整证据：`/mnt/nvme/LLM/0925/logs/ssd-publication-fix-20261017`；实机 `live-100843/verdict.json`。user仍为debug/raw严格子集，颜色未改。
- 本批只启停自有GPU5–9/18080隔离服务，已优雅停止；未操作用户8080、原SSD或r8日志。接手必须重新检查现场，不能用磁盘SHA冒充历史进程映射。
- 完整直接user部署命令：上述证据目录的 `complete-direct-user-command.txt`，保留GPU0–4、8080、原SSD/r8日志及容量；无T1池限制。
