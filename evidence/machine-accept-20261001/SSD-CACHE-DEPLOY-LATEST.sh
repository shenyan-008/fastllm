#!/usr/bin/env bash
# ############################################################################
# ⚠️ 警告：本文件**不是**任何记录中的"最新版部署命令"。
#   它是本 AI 于 2026-10-04 依据当前代码**自行拼装**的产物，**从未运行过**，
#   且以下部分**没有任何记录背书**：PYTHONPATH/TMPDIR 改到 build-rewrite、
#   磁盘/间隔/端口/可见卡取值、以及缺少 rewrite 新增开关的显式值。
#   **禁止直接用于部署或验收**；使用前必须由用户提供权威"最新版"并逐项核对。
#   唯一有出处的事实＝当前代码 测试/ssd_write_acceptance.py 的
#   environment() 与 server_cmd() 原样输出（见台账 §26 更正条目）。
# ############################################################################
set -euo pipefail
REPO=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
RUN=${RUN:-/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/one-session-${TAG:-deploy}}
mkdir -p "$RUN/tmp" "$RUN/cuda-cache" "$RUN/triton-cache" "$RUN/xdg-cache" "$RUN/cache"

export CUDA_DEVICE_ORDER=PCI_BUS_ID
export CUDA_VISIBLE_DEVICES=${CUDA_VISIBLE_DEVICES:-5,6,7,8,9}
export PYTHONPATH="$REPO/build-rewrite/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages"
export PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
# —— 线上 env 前缀（工具调用 / 多模态 / NUMA / dflash / 预热），原样保留 ——
export FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 FT_TOOLCALL_COMPAT_MODE=1
export FASTLLM_ACTIVATE_NUMA=ON FASTLLM_NUMA_THREADS=27
export FASTLLM_DFLASH_DRAFT_DEVICE=4 FASTLLM_CUDA_DFLASH_TP_BACKBONE=force
export FASTLLM_MULTIMODAL_PREFIX_CACHE=1 FASTLLM_CUDA_SERVING_WARMUP=1
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export SSD_LIB="$REPO/build-rewrite/tools/ftllm/libfastllm_tools.so"
# —— 运行目录（当前跑，不再用 9 月的老目录）——
export TMPDIR="$RUN/tmp" CUDA_CACHE_PATH="$RUN/cuda-cache" \
       TRITON_CACHE_DIR="$RUN/triton-cache" XDG_CACHE_HOME="$RUN/xdg-cache"
# —— SSD 前缀缓存开关（显式写死，不靠源码默认值）——
# —— 启动自检：**生产不启用**（2026-10-05 用户令「这个必须对标」）——
# 依据：业界四家（vLLM / SGLang / LMCache / Dynamo KVBM）都不做「启动期全量内容审计」；
#   我们的 SelfCheckStorage() 每次起服把**每一个检查点完整 Load 一遍** = 实读 ≈692 GB、
#   约 330 s 核时，并与第一个请求的 Load 争 CPU/内存带宽（实测多出约 2162 ms）。
#   详见 evidence/machine-accept-20261001/PLAN-20261005-SSD-HIT-PATH.md §3.4 / §10 与 EXPERIENCE.md。
# 验收（门⑦「已发布==可恢复」）时才需要它：验收链 evidence/tools/run_one_session.sh 默认开启，
#   且必须**全量**（禁止用 SELFCHECK_MAX=小数字 拿部分当通过，合同 §1⑦ / EXPERIENCE.md:473）。
# export FASTLLM_PREFIX_CACHE_SELFCHECK=1
export FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL=${SSD_INTERVAL:-256}
export FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS=8

/home/sy/miniconda3/envs/fastllm5/bin/ftllm server /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3 \
  --prefix_cache true --prefix_cache_dir "$RUN/cache" --prefix_cache_disk_gb ${SSD_DISK_GB:-128} \
  --prefix_cache_restore_policy always \
  --prefix_cache_checkpoint_interval ${SSD_INTERVAL:-256} --prefix_cache_checkpoint_jobs 8 \
  --prefix_cache_storage_version 4 \
  --speculative_algorithm dflash --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem \
  --host 0.0.0.0 --port ${SSD_PORT:-8081}
