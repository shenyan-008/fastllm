# 当前任务状态（2026-10-17）

唯一方案与最新证据：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)，当前完成批次见第 19 节；第 15–18 节保留旧失败/旧结构化版本历史。

| 工作项 | 真实状态 |
| --- | --- |
| 用户友好核心显示 | 已实现：L1/L2/SSD 实际命中、未命中、prefill/native tokens/s、图片/视频缓存与耗时；颜色不变 |
| 同源 debug/raw | user 数值全部选取 raw；完整 raw/server 保留，无 ANSI |
| native 计量 | committed queue 计数、post-prefill 单调窗口、Vision 单独计时已实现并验证 |
| Python 来源 | heartbeat 不触发首 token，callback/请求平均单独诊断，不冒充 native |
| host/T0 | 人类可读 19、颜色 8、Python 来源 5、production native T0 1；均通过 |
| 隔离 GPU | 5 个 HTTP 200；1-token unknown、普通/流式32、图片 MISS/HIT；native总数=API |
| 原配置 user | text/image 两个 HTTP200，实际终端与同源投影一致；仅一个 L1 显示，native数与API一致 |
| L2混合压力/完整缓存与性能矩阵 | 未完成；历史严格性能门禁仍失败，不重跑或放宽 |
| SSE测速、reasoning/answer分账 | 取消，不做 |

实现/测试 `a43dd401`；显示去重 `e7e4d89d`；最新文档以当前 Git HEAD 为准。
build `/mnt/nvme/LLM/0925/build/request-observability-20261016`；库 SHA256 `8aee93d6a4599497a7293a120eacf12daf444b0733daad3c16b037fed401f560`。

当前原配置 user server PID `372864` / colorizer `372865` 保留运行：8080、GPU0–4、原 SSD/r8 路径、818688-token 池。实际加载 maps/inode 证明、完整构建日志、数据哈希、原始输出、退出码与范围限制见唯一方案第 19 节。接手必须再次检查现场；无源码变化不重复构建/验收。
