# FastLLM 请求观测交接入口（2026-10-17）

唯一权威方案：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)，最新严格子集核验见第21节；历史实现与证据仍保留在原章节。

源码/分支保持原目录与 `fix/pstate-accesslog-silent-20261015`。先读父级/源码AGENTS、唯一方案、状态、handoff、next-window和流式actions，动作先留痕，检查Git和现场。

- 核心实现/测试 `a43dd401`；去重 `e7e4d89d`；各层查询投影 `2727f5df`；原始ID后缀 `3028a522`。
- user严格来自完整debug/raw；数值不推算，颜色不动。producer/schema与禁止独立计量测试均通过；本次36项host/T0、两短请求HTTP200、真实PTY逐字一致。
- 规则 `f615f3eb`；追加测试 `ee2077c9`；最新文档以HEAD为准。
- 原配置user server419532/colorizer419533保留8080；GPU0–4、原SSD/r8日志、818688池保持。接手必须重新只读检查，不自动启停。
- 库SHA256 `8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`；完整build/host/T0/实机/直接部署命令见方案21节。
- L2混合/压力、缓存账本与生命周期全矩阵、旧严格性能门禁未完成；SSE测速和reasoning/answer分账取消。

当前新增P0与完整问题账以唯一方案第22节为准：已完成后段prefill续聊仍只复用39936；prefill实时进度、SSD后台落盘和多模态可读性尚未修复。当前只读服务快照server466617/colorizer466618，不能沿用第21节旧PID；接手重新检查。第21节子集通过不等于这些问题已修。

严重等级以唯一方案第22.4节为准：已确认P0为B01（已修）与B02（未修）；B12/R01/R02仅在实际提交/账本错误证实后升级。
