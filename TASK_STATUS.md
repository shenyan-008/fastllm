# 当前请求观测状态（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)，当前计数见第25节。

| 工作项 | 状态 |
| --- | --- |
| B01追加图前置文本L1错退SSD | 已修复 |
| B02绝对分块发布门 | 已修复并通过T0/R3；原配置第二→第三请求时序仍未闭环 |
| 当前未闭环总数 | **16项：确认10、待核查5、性能门禁1** |
| user严格debug/raw子集 | 当前范围已通过；残余可读性归入未闭环项 |
| L2混合/压力与完整生命周期 | 未完成 |
| 旧严格HTTP性能门禁 | +0.734%失败，不重试/放宽 |
| SSE测速、reasoning/answer分账 | 已取消 |

固定build库SHA256：`9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb`。

B21最小修复/测试5e4b53c6已构建，库SHA256 a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b；CPU生产抽取T0和7168-token隔离GPU通过。新原生read/import/L1 publication字段见唯一方案26节，用户长上下文收益及读取瓶颈保持未闭环，当前仍16项。用户8080/原SSD/r8日志未操作。
