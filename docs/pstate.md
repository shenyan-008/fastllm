# FastLLM 自动 P-State

FastLLM 可以在模型和 CUDA context 常驻显存时自动管理 GPU 性能状态。空闲阶段进入 P8；新请求到达后，FastLLM 在进入模型处理前同步恢复 active 状态。权重、KV 和 CUDA context 不会因为 P-State 切换而重载。

当前实现直接通过 `ctypes` 加载宿主 NVIDIA 驱动的 `libnvidia-api.so.1`，调用 NVAPI 的 `NvAPI_GPU_SetForcePstate`。运行时**不依赖 `nvidia-pstated`**，也不会启动外部 P-State 守护进程。

启用前准备：

- 宿主 NVIDIA 驱动提供 `libnvidia-api.so.1`；
- `nvidia-smi` 可用，能查询 GPU PCI Bus ID 和利用率；
- 同一张 GPU 只运行一个 P-State 控制实例；
- 进程需要驱动允许的 NVAPI 控制权限。

## 部署命令

下面是本次合并后验收使用的 FastLLM Qwen3.8-27B-FP8 命令。构建产物位于固定的 `build` 根目录，GPU0–3 做 TP4，GPU4 未使用：

```bash
CUDA_VISIBLE_DEVICES=0,1,2,3 \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONPATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools \
LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools/ftllm:$LD_LIBRARY_PATH \
FASTLLM_PSTATE_ENABLE=1 \
FASTLLM_PSTATE_REQUIRED=1 \
FASTLLM_PSTATE_GPUS=0,1,2,3 \
FASTLLM_PSTATE_NVAPI_LIB=/lib/x86_64-linux-gnu/libnvidia-api.so.1 \
FASTLLM_PSTATE_IDLE_TIMEOUT_S=1800 \
FASTLLM_PSTATE_CONFIRM_S=60 \
FASTLLM_PSTATE_POLL_S=5 \
FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
/home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.90 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache false \
  --speculative_algorithm off \
  --max_batch 1 \
  --chunked_prefill_size 1024 \
  --model_name Qwen3.8-27B-FP8-PStateAcceptance \
  --low_gpu_mem \
  --host 127.0.0.1 \
  --port 18082
```

功能验收可以把计时压短：`FASTLLM_PSTATE_IDLE_TIMEOUT_S=3`、`FASTLLM_PSTATE_CONFIRM_S=2`、`FASTLLM_PSTATE_POLL_S=1`。生产部署建议保留上面 1800/60/5 秒配置，避免短暂空闲造成频繁切换。

## 工作方式

FastLLM API 中间件记录：

- `fastllm_requests_total`：请求总数；
- `fastllm_active_requests`：当前活动请求数；
- `fastllm_last_request_unix_seconds`：最近请求时间。

监管线程同时轮询 GPU 利用率。低利用率持续达到空闲超时和确认窗口后，直接 NVAPI 设置 P-State 8；请求到达时，`notify_request()` 先同步设置 active P-State 16，再进入模型处理。P-State 16 是交还驱动控制的恢复值，不表示固定硬件 P16。

监管器读不到指标、`nvidia-smi` 或 NVAPI 时按 busy 处理，不会误切到 P8。`FASTLLM_PSTATE_REQUIRED=1` 会让依赖缺失时启动失败；默认关闭功能时，普通 FastLLM 行为不变。

可调变量：

| 变量 | 默认值 | 作用 |
| --- | ---: | --- |
| `FASTLLM_PSTATE_ENABLE` | `0` | 是否启用直接 NVAPI 控制 |
| `FASTLLM_PSTATE_REQUIRED` | `0` | NVAPI 缺失时是否拒绝启动 |
| `FASTLLM_PSTATE_GPUS` | `CUDA_VISIBLE_DEVICES` 或 `0` | 要控制的 GPU 列表 |
| `FASTLLM_PSTATE_NVAPI_LIB` | `libnvidia-api.so.1` | NVAPI 动态库路径 |
| `FASTLLM_PSTATE_IDLE_TIMEOUT_S` | `1800` | 无请求后的空闲等待秒数 |
| `FASTLLM_PSTATE_CONFIRM_S` | `60` | 低利用率持续确认秒数 |
| `FASTLLM_PSTATE_POLL_S` | `5` | 监管轮询间隔 |
| `FASTLLM_PSTATE_UTIL_THRESHOLD` | `5` | GPU 利用率阈值（百分比） |
| `FASTLLM_PSTATE_LOW` / `FASTLLM_PSTATE_HIGH` | `8` / `16` | idle 与 active P-State 值 |
| `FASTLLM_PSTATE_METRICS_URL` | 当前服务 `/metrics` | 自定义指标地址 |

## 验收证据

本轮直接 NVAPI 实机验收使用 Qwen3.8-27B-FP8、GPU0–3：模型常驻显存约 13.7 GiB；ready 时 GPU 为 P0；空闲后四卡为 P8；请求返回 HTTP 200 并恢复 P0；请求结束后再次回到 P8。整个验收过程没有启动 `nvidia-pstated`。

- 实机日志（最终重构建后验收）：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-final-acceptance/acceptance.log`
- 服务日志（最终重构建后验收）：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-final-acceptance/server.log`
- 新构建目录：`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`
- 构建命令：`cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm`、`make -j36 fastllm_tools`
- 输入文件：`/mnt/nvme/LLM/0925/测试/prompt.txt`，15903922 bytes，mtime `2026-09-26 11:22:18.132254215 +0800`，GB18030 strict，SHA256 `3374356b160d51116578159403702246083b07d175541564dcab554ae763a890`，请求取解码后前 160 个字符。
- 最终构建日志：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-acceptance/final-build-retry-20261014.log`。

本功能只依赖 NVIDIA 驱动的 NVAPI/NVML 能力。`/mnt/nvme/LLM/0925/nvidia-pstated` 是独立的 GPL 项目，仅用于对照和历史验证，不属于 FastLLM 运行时依赖，也不应把其 GPL 源码链接进 FastLLM 核心。
