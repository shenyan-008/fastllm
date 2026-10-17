# 请求观测交接入口（2026-10-17）

唯一权威方案：[docs/request-observability-contract-20261016.md](docs/request-observability-contract-20261016.md)。**当前接续看27节，未闭环计数看25节，最小修复/构建看26节。**

- 源码/分支：本目录，`fix/pstate-accesslog-silent-20261015`；产品/测试 `5e4b53c6`，文档checkpoint以最新HEAD为准。
- 当前优先B21性能P0：上次用户117760-token恢复实测4269.352 tokens/s，**仍不能关闭**。`6aaaa367` 已实现记录级预取：T0 rchar/payload 5.71x→1.11x、load 1030→671-714ms（7 个 root 的内容/顺序/错误路径全部一致），新库 `f8fb93e2…ea2` 已构建；**服务仍跑旧库，需用户重启后才生效**，用户实测前不宣布达标。剩余：发布5.769s、每块串行解析/装配。
- 未闭环仍16项（确认10、待核查5、性能门禁1）；B01/B02核心已修范围保持，其他完整矩阵未因本次改善自动通过。
- 固定build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库SHA256 `a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b`。
- 用户原配置server70894/colorizer70895、8080、GPU0–4、原SSD/r8日志、818688池，在18:52:53 Asia/Taipei快照仍运行；监控72284每2秒、最多3600秒（约19:22到期），必须重新只读核对，不自动启停。
- 原始用户/监控证据 `/mnt/nvme/LLM/0925/logs/user-deploy-monitor-20261017T102123Z`；本次交接快照/请求证据 `/mnt/nvme/LLM/0925/logs/ssd-handoff-20261017T105140Z`；旧构建/T0/隔离证据 `logs/ssd-publication-fix-20261017`。
- 原完整直接user命令在唯一方案27.3及用户证据目录complete-direct-user-command.txt；不换SSD/日志/端口/GPU或加T1限制，不替换包装脚本。
- 新窗口复制入口：[docs/request-observability-next-window-prompt-20261016.md](docs/request-observability-next-window-prompt-20261016.md)。先记录actions再读取/命令；不把后台采样当AI实时分析，不重发已完成长请求来定位。
