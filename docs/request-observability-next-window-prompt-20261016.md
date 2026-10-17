# 新窗口入口（2026-10-17）

唯一权威方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)，先读全文，问题账22节，B02最新完成证据23节。

```text
接手续作FastLLM请求观测。源码/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015，分支fix/pstate-accesslog-silent-20261015。
先读父级/源码AGENTS、唯一方案、handoff/status/本入口和流式actions；每次行动先留痕，核对Git和服务，不覆盖现有改动。
B01原修复22611e85保持。B02新修复/测试f5d11ca4已完成：多模态snapshot边界改按currentLen-cacheLen，保留128页与完整chunk/状态校验。
生产T0与R3有效短跑三配置、换图、SSD重启13请求通过：3072→7168、换图3072、重启L3→L1恢复7168。R1取消/R2控制污染保留，禁止冒充有效矩阵。
固定build新库SHA256 9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb。官方独立clone/归因、build/host/T0/T1证据及完整直接user命令见23节。
尚未完成：prefill实时进度、SSD共享raw状态、图片显示收敛、L2混合/压力、早期ID/完整生命周期与全字段、旧+0.734%性能门禁。SSE测速和思考/回答分账取消。
user必须是完整debug/raw的严格子集，缺数据先补原生事实源，不独立采集/计量/推算补0，原颜色不改。用户8080/原SSD/r8日志本批未操作，未来现场重新查；不得混入T1容量/SSD。
不无变化重验P0，不重试旧失败性能或147456/256000长跑。固定build/logs/测试/SSD边界，显式SM75/make-j36；阶段中文本地checkpoint，不push/reset/clean、不改受保护master/旧build。
```

最新待办：核对用户原配置第二/第三请求raw，解释第二次未命中、第三次109568；不要重复长跑或在user层掩盖后台发布时序。
