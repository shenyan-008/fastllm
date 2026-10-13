# FastLLM P-State 直接 NVAPI 交接

## 当前目标

FastLLM 在模型和 CUDA context 常驻显存时，空闲自动进入 P8；请求到达后，在进入模型处理前恢复 active 状态。运行时不依赖 `nvidia-pstated`。

## 当前实现

- 分支：`master`；功能合并提交：`d8c9a78f2`；当前文档快照以 `git log -5` 的 HEAD 为准。
- `tools/fastllm_pytools/pstate_controller.py` 通过 `ctypes` 加载 `libnvidia-api.so.1`。
- 使用 NVAPI function IDs：枚举 GPU、读取 Bus ID、调用 `NvAPI_GPU_SetForcePstate`、卸载 NVAPI。
- 使用 `nvidia-smi --query-gpu=index,pci.bus_id` 把 FastLLM 的 GPU 列表映射到 NVAPI handles。
- `server.py` 中间件提供 `/metrics`，请求开始时同步通知控制器；流式响应结束或异常时减少 active 计数。
- active 使用 P-State 16，idle 使用 P-State 8；轮询只在请求总数未变化、active=0 且 GPU 利用率低时进入 idle。
- 活动代次校验防止后台轮询把刚收到请求的 active 状态写回 idle。
- `CMakeLists.txt` 显式同步 `server.py` 和 `pstate_controller.py` 到构建产物。

## 依赖边界

FastLLM 运行时需要宿主 NVIDIA 驱动的 `libnvidia-api.so.1` 和可用的 `nvidia-smi`。不需要 `nvidia-pstated`，不启动外部 helper，也不把 GPL 项目源码链接进 FastLLM。`/mnt/nvme/LLM/0925/nvidia-pstated` 只作为独立对照项目保留。

## 构建与实测证据

- 最终构建目录：`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`。
- 配置：`-DUSE_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=75`。
- 构建：`cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm`、`make -j36 fastllm_tools`；日志显示 `[100%] Built target fastllm_tools`，`error:` 数量为 0。
- 最终构建日志：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-acceptance/final-build-retry-20261014.log`。
- 直接 NVAPI T1 历史证据：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261013/20261013T170531-direct-nvapi-t1-acceptance-2e4f37.log`。
- 直接 FastLLM Qwen3.8-27B-FP8 E2E 最终证据：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-final-acceptance/acceptance.log`。
- 最终重构建后 E2E 观察：模型显存约 13.7 GiB；ready=P0；idle=P8；请求 HTTP 200 后恢复 P0；请求结束后回 P8；服务退出后显存归零；无 `nvidia-pstated` 残留。
- 最终验收输入：`/mnt/nvme/LLM/0925/测试/prompt.txt`，15903922 bytes，GB18030 strict，SHA256 `3374356b160d51116578159403702246083b07d175541564dcab554ae763a890`。

## 部署命令

详见 [`pstate.md`](pstate.md)。本次验收使用 GPU0–3、TP4、端口 18082、空闲测试参数 3 秒/2 秒/1 秒；生产部署使用 1800 秒/60 秒/5 秒。

## 继续工作前必须保持

- 不要恢复 `FASTLLM_PSTATE_BINARY` 或把 `nvidia-pstated` 变成运行依赖。
- 不要把 `/mnt/nvme/LLM/0925/nvidia-pstated` GPL 源码复制进 FastLLM 核心。
- 构建只使用 `/mnt/nvme/LLM/0925/build`，日志只写 `/mnt/nvme/LLM/0925/logs`。
- 任何新的实机测试先记录 GPU、进程、端口、模型、输入来源和 SHA256；短验收优先，禁止为定位重复长跑。
- 合并前只提交本功能文件，保留工作区中其他历史改动。
