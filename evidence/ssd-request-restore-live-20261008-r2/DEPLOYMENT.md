# 修正后部署（恢复 800K+ KV 池）

- 错误的 r1 启动已停止：r1 带有 `--tokens 262144`，不用于测试。
- 本轮修正版删除 `--tokens`；保留 `--max_context_length 262144`，它只限制单请求上下文，不把共享 KV 池限制为 256K。
- 源码分支：`fix/ssd-request-restore-20261007`
- 产品库：`build-master-7541-sm75-unit-20261007/tools/ftllm/libfastllm_tools.so`
- 产品库 SHA256：`33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467`
- 新缓存目录：本目录下的 `cache/`，不复用 r1 或历史缓存。
- L2：本实例明确 `off`；SSD 等待上限明确 `100000 ms`。

修正验收必须在启动日志中核对 `Namespace(... tokens=-1 ...)`，并核对 `KV Cache Token limit` 为实际自动容量（目标是恢复到 800K+ 量级，具体值以日志实测为准）。

监控由 `monitor_resources.py` 负责，记录 CPU、线程、进程读写、NVMe、文件系统和 GPU；事件监控记录 SSD 请求恢复、命中、失败、写入和排空日志。
