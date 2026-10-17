# 请求观测交接（2026-10-17）

唯一方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。当前未闭环15项的唯一计数见第25节；历史证据见22–24节。

B02核心绝对分块门已修并通过T0/R3/SSD重启，但用户原配置第二→第三请求命中时序待raw核对。仍待prefill实时进度、SSD共享raw状态、图片文案、L2压力、生命周期和性能门禁。

实现/测试 `f5d11ca4`；库SHA256 `9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb`。动作先留痕，不自动启停用户8080，不重试旧性能或长跑路径。
