# 本轮部署与监控

- 源码分支：`fix/ssd-request-restore-20261007`
- Git HEAD：`ce5a5bd9678b1d137e8ce83a3af965c067f941f8`
- 实际库：`/mnt/nvme/LLM/0925/fastllm/build-master-7541-sm75-unit-20261007/tools/ftllm/libfastllm_tools.so`
- 库 SHA256：`33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467`
- 新缓存目录：本目录下的 `cache/`，只用于本轮，不复用旧缓存。
- 本实例参数：L2 明确关闭；SSD 请求恢复等待明确设为 100000 ms；L2 容量参数保留 4 GiB 作为下一实例的显式对照。

监控文件：

- `resource-monitor.jsonl`：服务 PID 的 CPU/RSS/线程数、进程读写字节、`nvme0n1` 读写速率、文件系统空间、GPU 利用率/显存/功耗。
- `event-monitor.jsonl`：请求恢复、CACHE-HIT/MISS、进度、写入、spill、排空等服务日志事件。
- `hit-monitor.jsonl`：如另启命中监控，记录请求命中事件。

本实例是 L2-off 的第一阶段；它不能单独证明 L2-on。L2-on 需要使用另一新缓存目录和新的服务 PID 重启，并继续用同一套资源监控。
