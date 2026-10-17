# 当前任务状态（2026-10-17）

唯一权威方案、完整证据和部署命令：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)。最新实际 user 服务与真实终端实测见第 17 节；构建/此前 debug 实测见第 16 节，第 15 节保留此前失败。

| 工作项 | 真实状态 |
| --- | --- |
| user 为 debug/raw 精简投影，颜色不变 | 实现 `2357cfbd`；已构建；host/T0 和新库真实 raw 投影通过 |
| 旧 colorizer 断言 | 测试提交 `b782b26e` 修正；27 项 host/T0 全通过 |
| user/debug 原始事件一致、ready 前透传、完整纯文本日志 | 本批修复；host/T0 及真实 debug raw 投影验证 |
| 新库真实请求 | 原命令 debug 服务，两个请求均 HTTP 200，输入 1036、缓存 0、输出 32 |
| 独立 native user 环境 GPU 实测 | 已启动 user 原生进程及 colorizer；普通/流式均 HTTP 200，真实终端捕获验证通过 |
| 原生速度：提交计数、生成计时、callback 别名 | 仍未修复；不可靠速度未进入 user 投影 |
| 缓存重复、L1/L2 混合账本、状态传播、Vision 层级 | 仍有底层缺口，未扩展到本批修复 |
| 早期 public request ID、raw native finish/tool 顺序 | 仍待办；投影未重排 raw |
| 多模态追加图片前置文本 P0 | `22611e85` 已修并验收；本批不重复图片矩阵 |
| 完整分层压力与零性能回退 | 未完整验收；历史严格门禁约 +0.734% 仍失败 |
| SSE 测速、reasoning/answer 分账 | 用户已取消，不做 |

build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`；新库 SHA256 `3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44`。

最新按用户授权切换并保留 user 服务 PID `319645` / colorizer `319646`，8080、GPU 0–4、原 SSD/r8 日志、818688-token 池未改。真实 maps/inode 证据、输入哈希、原始日志与明确的验收边界均见唯一方案第 17 节（构建在第 16 节）。接手再查现场，不自动启停、不重复无变化的构建/验收。
