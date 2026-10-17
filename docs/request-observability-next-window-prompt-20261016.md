# 新窗口入口（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](request-observability-contract-20261016.md)，当前未闭环总数与分类看第25节。

```text
接手续作FastLLM请求观测。先读父级/源码AGENTS、唯一方案、handoff/status/本入口和流式actions，动作先留痕，核对Git与现场。
B01已修；B02绝对分块门已修并通过T0/R3，但用户原配置第二请求未新增命中、第三请求才命中109568，需第二/第三raw继续定位。
当前未闭环16项=确认10+待核查5+性能门禁1。不要把隔离R3通过说成全任务完成。
user严格是debug/raw子集；仍待prefill进度、SSD共享raw状态、图片文案、L2压力/账本、生命周期/ID和性能门禁。
固定build库SHA256 9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb；不要自动启停8080，不重试旧性能、P0或长跑，不push/reset/clean。
```

B21最小修复/测试5e4b53c6已构建；库SHA256 a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b。T0及7168-token隔离GPU通过：read1256.756ms、import795.407ms、L1发布432.379ms、总恢复3492.264tokens/s；不外推109568或4GB/s，保持16项未闭环。唯一方案26节和logs/ssd-publication-fix-20261017为入口。只启停自有隔离18080，用户8080/原SSD/r8日志未操作。
