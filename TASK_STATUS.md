# 当前请求观测状态（2026-10-17）

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。当前计数见25节，最新批次见26节。

| 工作项 | 状态 |
| --- | --- |
| B01追加图前置文本L1错退SSD | 已修复 |
| B02绝对分块发布门 | f5d11ca4已修；原配置第二→第三请求时序待收敛 |
| B21 SSD恢复性能P0 | 5e4b53c6修复发布重复扫描，T0/构建/7168-token隔离GPU通过；长上下文收益与读取瓶颈未闭环 |
| 当前未闭环总数 | **16项：确认10、待核查5、性能门禁1** |
| user严格debug/raw子集 | 当前范围通过，颜色未改；残余显示/生命周期见25节 |
| 旧严格HTTP性能门禁 | +0.734%失败，不重试/放宽 |
| SSE测速、reasoning/answer分账 | 已取消 |

当前固定build库SHA256：`a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`。证据 `logs/ssd-publication-fix-20261017`；用户8080/原SSD/r8日志未操作，不自动启停。
