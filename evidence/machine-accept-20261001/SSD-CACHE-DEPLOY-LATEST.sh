#!/usr/bin/env bash
# ============================================================================
# SSD 前缀缓存 · 最新版部署命令（2026-10-04）
# 与旧版的唯一差别 = 把 Python 包路径 / 临时目录 / 缓存目录 从旧的
#   /mnt/nvme/LLM/0925/fastllm/build-ssd/...（9 月）换成当前
#   /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/...
# 其余口径（线上 env 前缀、模型/草稿/tp/参数）一律照旧，不擅自增删。
# 库锚定：build-rewrite/tools/ftllm/libfastllm_tools.so
#   SHA256=c82282b1a9397b99d01f28174fadf3a870daf2e97de4c31dc27640197130349f
# ============================================================================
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
export FASTLLM_PREFIX_CACHE_SELFCHECK=1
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
