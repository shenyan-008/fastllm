> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **历史快照提示（2026-10-16）**：本文记录 2026-10-14 的 P-State 交接，部署路径和 master 状态均为历史证据。当前分支、观测模式、请求日志合同和下一步以 [request-observability-handoff-20261016.md](request-observability-handoff-20261016.md) 与 [request-observability-next-window-prompt-20261016.md](request-observability-next-window-prompt-20261016.md) 为准。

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

## 2026-10-14 官方更新与当前运行窗口

官方远端 `origin/master` 已抓取到 `e3da9ac538128a7871c147295c2c0e434dd225fb`，本地分支为 `codex/official-master-20261014`。它尚未合并到本地 `master`；官方合并分析基线为 `034be8fac`。

共同基线是 `a2ff521f61820e1972a84e494cda58c0c2572c5f`。无写入冲突分析报告显示只有以下两个文件冲突：

- `src/model.cpp`：本地有加载计时、流式加载、原始区间读取和预取改动；官方也修改了同一加载与模型执行路径。以官方代码为基础，逐块恢复本地仍需要的加载/计时/预取逻辑。
- `src/models/qwen4_exp.cpp`：本地与官方都修改了 Qwen4 的预填充、CUDA Graph、GDN、MoE 和缓存路径。必须按函数和数据流逐块合并，不能整文件选择一侧。

`tools/fastllm_pytools/pstate_controller.py`、`tools/fastllm_pytools/server.py`、`CMakeLists.txt` 和 `test/api/test_pstate_controller.py` 不在冲突文件中，但合并后仍需检查官方 CMake/运行时改动是否保持 Python 文件复制和直接 NVAPI 初始化。

当前五卡业务服务由 `tmux` 会话 `fastllm-pstate-dflash-r2` 保持运行，端口 `8080`；独立 watchdog 由 `fastllm-pstate-watchdog-r2` 保持运行。合并前不要 checkout、merge、rebase、重启服务或改写 SSD 缓存目录。

当前服务验收摘要：`summary.json` 为 `pass_monitoring`，`direct_nvapi_enabled=true`、`active_mode=true`、`idle_mode=true`、`http_200=true`、`dflash_seen=true`。后续随机请求产生的原始日志都在 `logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/`。

## 交接后的唯一工作顺序

1. 先读取 `AGENTS.md`、本文件、`docs/pstate.md`、`docs/pstate-official-merge-handoff-20261014.md` 和 `docs/pstate-auto-next-window-prompt-20261014.md`。
2. 核对服务和 watchdog 两个 `tmux` 会话、端口 8080、GPU0–4 显存、`monitor.jsonl` 和 `watchdog.jsonl` 的最新 mtime。
3. 使用独立干净 worktree 从本地 `master` 开始，合并 `codex/official-master-20261014`；只处理 `src/model.cpp` 和 `src/models/qwen4_exp.cpp` 两个冲突。
4. 先做源码静态检查和单元测试，再在 `/mnt/nvme/LLM/0925/build` 下新建 SM75 构建目录，使用 `cmake -DCMAKE_CUDA_ARCHITECTURES=75` 和 `make -j30 fastllm_tools`。
5. 先 T0/T1 复现，再做一次最终五卡 DFlash + SSD + L2 + 直接 NVAPI 验收；不得为了定位重复长跑。
6. 合并后通过构建、单测和实机验收，再将合并提交带回本地 `master`；当前运行服务在新构建验收通过前继续使用旧构建。
