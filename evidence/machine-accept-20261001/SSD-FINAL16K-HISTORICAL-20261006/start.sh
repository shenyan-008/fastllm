#!/usr/bin/env bash
RUN=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/t1-verify-b1b-20261005
echo $$ > "$RUN/server.pid"
export CUDA_VISIBLE_DEVICES=5,6,7,8,9 CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages
export PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
export FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 FT_TOOLCALL_COMPAT_MODE=1
export FASTLLM_ACTIVATE_NUMA=ON FASTLLM_NUMA_THREADS=27
export FASTLLM_DFLASH_DRAFT_DEVICE=4 FASTLLM_CUDA_DFLASH_TP_BACKBONE=force
export FASTLLM_MULTIMODAL_PREFIX_CACHE=1 FASTLLM_CUDA_SERVING_WARMUP=1
# A5 验证：不设 FASTLLM_PREFIX_CACHE_SELFCHECK（生产默认关闭启动自检）
export FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL=256 FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS=8
# 【R11 如实标注·2026-10-05】本变量在**当前源码里是空操作**：`grep -rn FASTLLM_PREFIX_RESTORE_PROFILE src/`
# 已无任何读点，`[restore-profile]` 行只对当时的临时插桩构建有效。为保持与 A1/A2/A3 那轮的启动行
# 完全一致（A/B 只有库不同）故保留原样，但**不得**再把它的输出当"本版本的量"引用。
export FASTLLM_PREFIX_RESTORE_PROFILE=1
export FASTLLM_PREFIX_CACHE_CAPTURE_TRACE=1
export TMPDIR="$RUN/tmp" CUDA_CACHE_PATH="$RUN/cuda-cache" XDG_CACHE_HOME="$RUN/xdg-cache" TRITON_CACHE_DIR="$RUN/triton-cache"
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
exec /home/sy/miniconda3/envs/fastllm5/bin/python3 -m ftllm.cli server /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3 --prefix_cache true \
  --prefix_cache_dir /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/t0-load-split/store --prefix_cache_disk_gb 128 --prefix_cache_restore_policy always \
  --prefix_cache_checkpoint_interval 256 --prefix_cache_checkpoint_jobs 8 --prefix_cache_storage_version 4 \
  --speculative_algorithm dflash --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem \
  --host 0.0.0.0 --port 8080
