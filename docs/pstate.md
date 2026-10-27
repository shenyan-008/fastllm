> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# FastLLM 自动 P-State

> 2026-10-19 approved source defaults: idle timeout 5 s, low-utilization
> confirmation 5 s, polling 5 s, utilization threshold 5%. Explicit environment
> overrides remain supported. P-State itself remains opt-in. Historical
> commands and acceptance records below retain their original timing values;
> they do not define the current defaults. This update does not rebuild,
> deploy, query GPU hardware, or issue inference requests.


FastLLM 可以在模型和 CUDA context 常驻显存时自动管理 GPU 性能状态。空闲阶段进入 P8；新请求到达后，FastLLM 在进入模型处理前同步恢复 active 状态。权重、KV 和 CUDA context 不会因为 P-State 切换而重载。

当前实现直接通过 `ctypes` 加载宿主 NVIDIA 驱动的 `libnvidia-api.so.1`，调用 NVAPI 的 `NvAPI_GPU_SetForcePstate`。运行时**不依赖 `nvidia-pstated`**，也不会启动外部 P-State 守护进程。

## 2026-10-16 当前观测模式边界

当前工作区是 `fix/pstate-accesslog-silent-20261015`，请求观测合同见
[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。

P-State 自轮询的成功本机 `/metrics` access-log 静默是内部行为，默认保持启用；它不等于把
所有 P-State、scheduler 或 DFlash 诊断刷到用户终端。用户观测必须显式设置：

```bash
export FASTLLM_OBSERVABILITY_MODE=user
```

可选值为 `off`（默认，保持既有终端行为）、`user`（统一请求/缓存/速度事件）和 `debug`
（详细诊断写 debug 日志）。颜色只属于 `user` 模式的展示层，`server.log` 始终是纯文本。
L1/L2/L3 命中来源、提升目标、有效复用 token 和 SSD 读取/恢复速度在可靠性合同通过前不能
作为产品事实显示。

启用前准备：

- 宿主 NVIDIA 驱动提供 `libnvidia-api.so.1`；
- `nvidia-smi` 可用，能查询 GPU PCI Bus ID 和利用率；
- 同一张 GPU 只运行一个 P-State 控制实例；
- 进程需要驱动允许的 NVAPI 控制权限。

## 历史部署命令（2026-10-14，保留作证据）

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

上述 1800/60/5 秒和 3/2/1 秒命令保留为历史部署与压缩验收记录。当前源码默认由用户明确指定为 5/5/5 秒、利用率阈值 5%；显式环境变量仍可覆盖。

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
| `FASTLLM_PSTATE_IDLE_TIMEOUT_S` | `5` | 无请求后的空闲等待秒数 |
| `FASTLLM_PSTATE_CONFIRM_S` | `5` | 低利用率持续确认秒数 |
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

## 历史五卡业务部署与交接状态（2026-10-14）

当前业务服务使用 GPU0–3 做 TP，GPU4 做 DFlash 草稿卡；SSD 前缀缓存根目录固定在 `/mnt/nvme/LLM/0925/SSD`。下面是生产空闲时间参数（1800/60/5）的部署命令：

```bash
cd /mnt/nvme/LLM/0925/fastllm && env \
  CUDA_VISIBLE_DEVICES=0,1,2,3,4 \
  CUDA_DEVICE_ORDER=PCI_BUS_ID \
  PYTHONUNBUFFERED=1 \
  PYTHONPATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages \
  LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools/ftllm:$LD_LIBRARY_PATH \
  FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 \
  FT_TOOLCALL_COMPAT_MODE=1 \
  FASTLLM_ACTIVATE_NUMA=ON \
  FASTLLM_NUMA_THREADS=27 \
  FASTLLM_DFLASH_DRAFT_DEVICE=4 \
  FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
  FASTLLM_MULTIMODAL_PREFIX_CACHE=1 \
  FASTLLM_CUDA_SERVING_WARMUP=1 \
  FASTLLM_PSTATE_ENABLE=1 \
  FASTLLM_PSTATE_REQUIRED=1 \
  FASTLLM_PSTATE_GPUS=0,1,2,3,4 \
  FASTLLM_PSTATE_NVAPI_LIB=/lib/x86_64-linux-gnu/libnvidia-api.so.1 \
  FASTLLM_PSTATE_IDLE_TIMEOUT_S=1800 \
  FASTLLM_PSTATE_CONFIRM_S=60 \
  FASTLLM_PSTATE_POLL_S=5 \
  FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
  /home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/qwen38-master-pstate-deploy-20261014 \
  --prefix_cache_disk_gb 128 \
  --prefix_cache_restore_policy always \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 4 \
  --prefix_cache_storage_version 4 \
  --prefix_cache_checkpoint_interval 256 \
  --prefix_cache_checkpoint_jobs 8 \
  --chunked_prefill_size 2048 \
  --speculative_algorithm dflash \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --speculative_num_draft_tokens 8 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  --host 0.0.0.0 \
  --port 8080
```

当前后台五卡服务使用同一套业务参数，验收阶段只把 P-State 时间压缩为 `FASTLLM_PSTATE_IDLE_TIMEOUT_S=3`、`FASTLLM_PSTATE_CONFIRM_S=2`、`FASTLLM_PSTATE_POLL_S=1`。独立 `tmux` 会话和证据目录如下：

- 服务/持续采样会话：`fastllm-pstate-dflash-r2`。
- 独立 watchdog 会话：`fastllm-pstate-watchdog-r2`。
- 服务日志：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/server.log`。
- 每秒 GPU、进程和 `/metrics` 记录：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/monitor.jsonl`。
- 独立 watchdog 记录：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/watchdog.jsonl`。
- watchdog 告警历史：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/watchdog-alerts.jsonl`。
- 验收摘要：`/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/dflash-five-gpu-acceptance-20261014-r2/summary.json`。

五卡 DFlash + SSD + L2 + P-State 短验收已经通过：DFlash GPU4 已识别，HTTP 200，空闲前后五卡均 P8，请求期间恢复 P0，请求结束后回 P8，服务持续运行。历史 watchdog 在 `03:48:14` 记录过一次单采样窗口告警；原始时间线显示下一秒已恢复 P0 并返回 HTTP 200。watchdog 现已改为连续三个采样点才告警，历史记录保留不覆盖。

## 官方更新合并状态

- 官方合并分析基线：`034be8fac`；当前 HEAD 以 `git log -5` 为准。
- 功能合并提交：`d8c9a78f2`。
- 官方最新分支已拉到本地：`codex/official-master-20261014`，提交 `e3da9ac538128a7871c147295c2c0e434dd225fb`。
- 合并基线：`a2ff521f61820e1972a84e494cda58c0c2572c5f`。
- 官方分支比旧官方基线新增 23 个提交；尚未合并回本地 `master`。
- `git merge-tree` 只报告两个真实冲突文件：`src/model.cpp` 和 `src/models/qwen4_exp.cpp`。
- 冲突集中在模型加载/计时/预取和 Qwen4 推理路径；P-State 文件 `pstate_controller.py`、`server.py`、测试文件没有冲突。
- 合并必须在独立干净 worktree 完成，不能在当前有历史脏改动且有服务运行的目录直接 merge。

相关冲突交接见 [`pstate-official-merge-handoff-20261014.md`](pstate-official-merge-handoff-20261014.md)。
