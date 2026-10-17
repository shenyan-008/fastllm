# 新窗口入口（2026-10-17）

唯一方案与最新证据：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)，最新看第21节，历史章节保持历史时态。

```text
接手FastLLM请求观测。源码/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015，分支fix/pstate-accesslog-silent-20261015。
先读父级/源码AGENTS、唯一方案、AGENT_HANDOFF、TASK_STATUS、handoff、本入口、流式actions；每次动作先落盘，不覆盖已有提交和修改。
user严格是debug/raw的友好显示子集：新增数据必须debug/raw先产生并验证，user只筛选/标签/终端格式，禁止独立计量、缓存判断、推算补数。原颜色不改。
当前实现2727f5df/3028a522，核心native计量a43dd401；测试ee2077c9，规则f615f3eb。28投影含native emitter+8颜色通过；原配置两短请求HTTP200，实际ANSI终端与同源raw投影逐字一致。
build /mnt/nvme/LLM/0925/build/request-observability-20261016；库SHA256 8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560。
当前user419532/colorizer419533保留8080、GPU0–4、原SSD/r8日志、818688池。只是快照，接手重新检查；不要自动启停。完整直接user部署命令和证据见方案21节。
未完成：L2混合/压力、完整缓存账本/工具生命周期矩阵、早期request注册时序、旧严格+0.734%性能门禁。P0无变化不重验，旧性能失败不重试、不放宽；SSE测速和reasoning/answer分账取消。
无源码变化不重复构建/验收，构建SM75/-j36固定build。实机前host/T0判定，输入只从测试读取先记录哈希。保护原SSD/历史日志；不push/reset/clean、不改受保护master/旧build。
```

当前新增P0与完整问题账以唯一方案第22节为准：已完成后段prefill续聊仍只复用39936；prefill实时进度、SSD后台落盘和多模态可读性尚未修复。当前只读服务快照server466617/colorizer466618，不能沿用第21节旧PID；接手重新检查。第21节子集通过不等于这些问题已修。

严重等级以唯一方案第22.4节为准：已确认P0为B01（已修）与B02（未修）；B12/R01/R02仅在实际提交/账本错误证实后升级。
