export CUDA_VISIBLE_DEVICES="GPU-1087634a-a22a-9380-b46a-112452c99e29,GPU-be80b52c-a714-3d20-1bc9-784077bccea6,GPU-e8d5c00b-e81c-1680-50c0-b75a2b505026,GPU-af201705-3bd5-04c8-7d4f-6f51bb080666,GPU-f57dafff-9123-c316-e67c-012583f758b0,GPU-5336f54f-64af-f720-e300-ad5678aca14b,GPU-0980fe73-c290-459e-d554-699483f51d5d,GPU-b28aa509-49fa-c8cf-7194-aee199a63b31,GPU-c342e7fc-5c5e-ef70-8306-cab5dfbcd8c3,GPU-2fbe6b78-2dd3-7525-ef21-071c4d072131"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/build-sm75/fastllm-defense/tools
export PYTHONDONTWRITEBYTECODE=1
export TMPDIR=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp/pp2-locked
export FASTLLM_PP=1
export FASTLLM_QWEN4_PP_DEVICES='cuda:0,1,2,3,4;cuda:5,6,7,8,9'
export FASTLLM_QWEN4_ENABLE_MTP=1
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB
export HF_HOME=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/task-cache/huggingface HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
/home/sy/miniconda3/envs/fastllm6/bin/python -B -m ftllm.cli server /mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4 --tp 0\,1\,2\,3\,4\,5\,6\,7\,8\,9 --atype float16 --low_gpu_mem --gpu_mem_ratio 0.9 --kv_cache_dtype fp8_e4m3 --max_batch 1 --chunked_prefill_size 128 --mtp 1 --ngram_device disk --max_context_length 8192 --tokens 8192 --prefix_cache false --temperature 0 --top_p 1 --top_k 1 --repeat_penalty 1 --enable_thinking false --startup-progress ndjson --model_name qwen38-8k-pp2 --host 127.0.0.1 --port 18100 
