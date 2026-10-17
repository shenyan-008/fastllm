# 请求观测交接（2026-10-17）

唯一方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。最新严格debug/raw子集核验与所有证据在第21节；本文件不重复方案正文。

当前实现2727f5df/3028a522，核心native计量a43dd401保持；测试ee2077c9，规则f615f3eb。36项host/T0通过；两原配置短请求HTTP200；实际终端与同源raw投影逐字一致。

user server419532/colorizer419533保留8080；GPU0–4、原SSD、r8日志、818688池保持。SHA256、maps/inode、完整build/host/T0/短跑和直接user部署命令均见方案21节。接手先重新检查现场。

L2混合压力、完整缓存/生命周期矩阵、旧严格性能门禁未完成；不重跑P0、不重试旧失败性能路径。取消功能不恢复，动作先留痕，阶段中文本地checkpoint。

当前新增P0与完整问题账以唯一方案第22节为准：已完成后段prefill续聊仍只复用39936；prefill实时进度、SSD后台落盘和多模态可读性尚未修复。当前只读服务快照server466617/colorizer466618，不能沿用第21节旧PID；接手重新检查。第21节子集通过不等于这些问题已修。
