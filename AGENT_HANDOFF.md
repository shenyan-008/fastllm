# 请求观测交接入口（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。完整问题账见22节，B02最新完成状态与全部证据见23节。

- 当前分支不变；实现/测试f5d11ca4修复多模态恢复后快照发布停滞。B01修复22611e85保持。
- R3有效矩阵13个HTTP200：前段3072→后段7168，换图3072，SSD重启L3→L1恢复7168；无L2压力或性能全矩阵声明。
- 库SHA256 9ffe67bbadb453df0f0fd2a5e1a25e95cd4ade8c894c02ab4a28e6e2ccc52abb，固定build；构建、host/T0/T1、原始日志与完整直接user命令见23节。
- B02是多模态扩展的发布门错误；官方独立调研目录与归因见23.1。
- 仍待：prefill实时进度、SSD共享raw状态、图片可读性、L2混合/压力、早期ID/生命周期与旧性能门禁。user严格来自debug/raw，颜色不改。
- 本代理只启停隔离18080服务，未操作用户8080/原SSD/r8日志。现场必须重新检查，不能沿用历史PID。
- 每次行动先留痕；固定build/logs/测试/SSD目录；源码自审后SM75/make-j36；禁止重试旧失败性能、无变化P0、长跑定位或push/reset/clean。
