# 请求观测交接（2026-10-17）

唯一方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。最新实现和验收在第19节；本文件不重复方案正文。

核心实现/测试 `a43dd401`；显示去重 `e7e4d89d`。人类可读user、native committed计数/单调窗口、prefill排除Vision、Python来源区分完成；33项host/T0、隔离5请求、原配置2请求通过。

当前新库SHA256 `8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`，原配置user服务 `372864` / `372865` 保留8080运行，GPU/SSD/r8日志/容量不变。实际maps、输入来源、原始终端与完整构建证据均在唯一方案第19节。

L2混合压力、全缓存与性能合同未完成，旧严格性能失败保留；取消功能不恢复。接手实时留痕、核对Git和现场、无源码变化不重复验收，不自动启停用户服务。
