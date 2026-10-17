# 请求观测交接入口（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。历史问题账见22节，P0修复与隔离证据见23节，用户原配置第二→第三命中观察见24节，当前未闭环总数见25节。

- 当前分支：`fix/pstate-accesslog-silent-20261015`。核心代码/测试 `f5d11ca4`，文档最新checkpoint以HEAD为准。
- B01已修；B02绝对分块发布门已修并通过T0/R3，但用户原配置后台发布/查询时序仍未闭环。当前未闭环共16项：确认10、待核查5、性能门禁1。
- 固定build库SHA256：`9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb`。
- user严格来自debug/raw，颜色不变；仍待prefill实时进度、SSD共享raw状态、图片文案、L2混合/压力、生命周期和早期ID。
- 本代理只启停过隔离18080服务，未操作用户8080/原SSD/r8日志；接手必须重新检查现场。

B21为新增SSD恢复P0性能问题。实现/测试5e4b53c6已构建；库SHA256 a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b。CPU生产抽取T0及7168-token隔离GPU通过：read1256.756ms、import795.407ms、L1发布432.379ms、总恢复3492.264tokens/s。用户109568-token端到端收益和读取侧仍未闭环，保持16项。唯一方案第26节；本代理未操作用户8080/原SSD/r8日志。
