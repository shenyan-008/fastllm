# 新窗口入口（2026-10-17）

唯一权威方案：[docs/request-observability-contract-20261016.md](request-observability-contract-20261016.md)，当前未闭环计数见25节，最新B21状态和证据见26节。

```text
接续FastLLM请求观测，先读父级/源码AGENTS、唯一方案和交接指针，流式定位actions；每个动作先留痕，核对Git及实际现场，保留已有修改。
当前分支fix/pstate-accesslog-silent-20261015；最新实现/测试5e4b53c6，文档HEAD为准。B01、B02绝对分块门已修；B02原配置第二→第三请求时序未闭环。
新增B21 SSD恢复性能P0：发布逐页重扫整段前缀已修，生产抽取T0、固定build和7168-token隔离GPU通过，原生profile区分read/import/L1 publication。用户109568-token收益及读取侧未关闭；不外推4GB/s或零性能回退。
当前未闭环16项=确认10+待核查5+性能门禁1。user必须为debug/raw严格投影，颜色不动；SSE测速与reasoning/answer分账保持取消。
固定build /mnt/nvme/LLM/0925/build/request-observability-20261016；动态库SHA256 a90cebed2c262d2c057133028076a1b338cb33622676bdc4df850891eb10257b。
最新证据 /mnt/nvme/LLM/0925/logs/ssd-publication-fix-20261017；完整原user命令为该目录complete-direct-user-command.txt，保留GPU0–4/8080/原SSD/r8日志/容量，没有T1限制。
本批只启停自有GPU5–9/18080隔离服务，已优雅停止；未向用户8080发请求或信号。必须再次检查现场，不自动启停，不push/reset/clean，不重试旧性能或长跑。
```
