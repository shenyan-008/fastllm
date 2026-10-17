# 新窗口入口（2026-10-17）

唯一方案与最新实现证据：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)，当前看第19节，旧失败/草稿在15–18节，不作当前状态。

```text
接手FastLLM请求观测，源码 /mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015，分支fix/pstate-accesslog-silent-20261015。
先读父级/源码AGENTS、唯一方案全文、AGENT_HANDOFF、TASK_STATUS、handoff、本入口和流式定位actions；每次动作实时先落盘，核对git状态，不覆盖新改动。

已完成当前批次：a43dd401核心实现/测试，e7e4d89d显示去重。人类可读user（不再结构化debug字段）、同源raw数值、原颜色、native committed计数及post-prefill单调速度、Vision排除、callback来源区分均已实现。
33项host/T0通过；GPU5–9隔离5请求及原配置user2请求均HTTP200。实际terminal、native/API计数、maps/inode、哈希与完整日志见唯一方案19节。

build /mnt/nvme/LLM/0925/build/request-observability-20261016
库SHA256 8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560
当前原配置user server372864/colorizer372865保留8080运行，GPU0–4、原SSD/r8日志、818688池不变；接手再次查现场，不自动启停。完整直接命令为19节引用文件，第13节原命令仅两个mode改user。

未完成：L2混合/压力、完整缓存与性能合同；旧严格门禁约+0.734%仍失败，不重跑或放宽。P0多模态22611e85保留，不无变化重验；SSE测速和reasoning/answer分账取消。
后续按最新用户指令收敛范围；不重复已完成批次，不误报全任务完成。固定build/logs/测试/SSD边界，SM75和make-j36，源码自审后才构建；实机前host/T0，输入来源先哈希留痕，阶段中文本地checkpoint，不push/reset/clean，不改受保护源码/build。
```
