> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 下方旧脚本/旧构建路径保留历史，不能作为当前部署命令。最新候选的完整直接命令在 `logs/inference-only-heartbeat-20261020T024449387374Z/DEPLOY-COMMAND.txt`，但用户启动仍失败；不得自动执行或保证启动成功。

# 最新构建日常部署（默认系统页缓存）与显式直读开发测试

默认要求：日常部署允许Linux系统页缓存，O_DIRECT关闭。源代码未设置变量即关闭；本部署入口无参数明确写0，不继承外部遗留1。只有开发时明确指定`--direct-io`才启用物理SSD直读。入口文件名中的direct为历史命名，不代表无参数默认直读。

日常部署：

```bash
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019/docs/request-observability-user-deploy-direct-20261019.py
```

仅当用户明确要开发物理直读测试时：

```bash
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019/docs/request-observability-user-deploy-direct-20261019.py --direct-io
```

两者只使用最新构建`/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019`，固定库SHA256 `85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1`，运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc。默认值/入口模板已做纯参数选择与语法控制，未运行此入口、未启停服务。用户入口会先检查8080和已有服务，遇占用即退出、不杀进程；启动一次、每2秒监控3600秒并核对实际读模式、加载库/端口/KV。ready只有GET /v1/models，不发推理请求，实际请求始终用户发起；失败无重启/回退/清缓存/GPU复位。

## 日常服务直接启动命令（不用部署入口）

下面是默认允许系统页缓存的完整原生启动命令。执行前由用户自行处理旧服务；此命令只启动和保存服务日志，不自动启动额外监控。仅开发直读测试时把其中的0改1。助手没有执行下面命令。

```bash
FASTLLM_RUN=/mnt/nvme/LLM/0925/logs/user-serving-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$FASTLLM_RUN" \
  /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tmp \
  /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/cuda-cache \
  /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/triton-cache \
  /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/xdg-cache

CUDA_VISIBLE_DEVICES=0,1,2,3,4 \
CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONPATH=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages \
LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tools/ftllm:/usr/local/cuda-13.4/lib64:${LD_LIBRARY_PATH:-} \
FASTLLM_OBSERVABILITY_MODE=user \
FASTLLM_PREFIX_CACHE_DIRECT_IO=0 \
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
FASTLLM_PSTATE_IDLE_TIMEOUT_S=5 \
FASTLLM_PSTATE_CONFIRM_S=5 \
FASTLLM_PSTATE_POLL_S=5 \
FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
TMPDIR=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tmp \
CUDA_CACHE_PATH=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/cuda-cache \
TRITON_CACHE_DIR=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/triton-cache \
XDG_CACHE_HOME=/mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/xdg-cache \
/home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/qwen38-observability-off-compat-20261016 \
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
  --port 8080 \
  2>&1 | \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  /mnt/nvme/LLM/0925/build/request-observability-adoption-view-20261019/tools/ftllm/terminal_colorizer.py \
  --mode user \
  --log "$FASTLLM_RUN/server.log" \
  --raw-log "$FASTLLM_RUN/raw.log" \
  --tty /dev/tty
```

显式=0用于日常命令稳妥覆盖外部环境；源码本身即使整行不写也默认关闭直读。开关在进程启动读取，改父shell变量不会改变已运行进程。页缓存命中是合法生产加速，但含缓存的tokens/s不能冒充物理SSD直读验收；本次物理基准仍为18273.477tokens/s/6836.575ms，20K未达、全局无退化未证明。

详细留痕：[当前状态](request-observability-current-state-20261019.md)、[操作台账](request-observability-actions-ledger-20261019.md)、[证据清单](request-observability-physical-direct-evidence-20261019.json)。
