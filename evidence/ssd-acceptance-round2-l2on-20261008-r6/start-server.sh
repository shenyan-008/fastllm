#!/usr/bin/env bash
set -euo pipefail
RUN_DIR="$(cd "$(dirname "$0")" && pwd)"
export CUDA_VISIBLE_DEVICES=0,1,2,3,4
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONNOUSERSITE=1
export PYTHONUNBUFFERED=1
export PYTHONDONTWRITEBYTECODE=1
export PYTHONPATH="/mnt/nvme/LLM/0925/fastllm/build-master-7541-sm75-unit-20261007/tools"
export LD_LIBRARY_PATH=/usr/local/cuda-13.4/lib64
export TMPDIR="$RUN_DIR/tmp"
export CUDA_CACHE_PATH="$RUN_DIR/cuda-cache"
export TRITON_CACHE_DIR="$RUN_DIR/triton-cache"
export XDG_CACHE_HOME="$RUN_DIR/xdg-cache"
export FASTLLM_ACTIVATE_NUMA=ON
export FASTLLM_NUMA_THREADS=27
export FASTLLM_DFLASH_DRAFT_DEVICE=4
export FASTLLM_CUDA_DFLASH_TP_BACKBONE=force
export FASTLLM_MULTIMODAL_PREFIX_CACHE=1
export FASTLLM_CUDA_SERVING_WARMUP=1
export FASTLLM_PREFIX_CACHE_SPILL_STATS=1
export HF_HUB_OFFLINE=1
export TRANSFORMERS_OFFLINE=1
printf '%s\n' "$$" > "$RUN_DIR/server.pid"
exec /home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --max_context_length 262144 \
  --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/fastllm/evidence/ssd-acceptance-round2-l2on-20261008-r6/cache \
  --prefix_cache_storage_version 4 \
  --prefix_cache_disk_gb 256 \
  --prefix_cache_restore_policy auto \
  --prefix_cache_restore_timeout_ms 100000 \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 4 \
  --prefix_cache_checkpoint_interval 1024 \
  --prefix_cache_checkpoint_jobs 2 \
  --speculative_algorithm dflash \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  --host 0.0.0.0 \
  --port 8080 \
  --startup-progress ndjson >"$RUN_DIR/server.log" 2>&1
