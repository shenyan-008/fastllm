# 最新接手提示词：FastLLM 直接 NVAPI P-State

你接手的是 `/mnt/nvme/LLM/0925/fastllm` 的 FastLLM P-State 功能。先读取：

1. `/mnt/nvme/LLM/0925/fastllm/AGENTS.md`；
2. `/mnt/nvme/LLM/0925/fastllm/docs/pstate.md`；
3. `/mnt/nvme/LLM/0925/fastllm/docs/pstate-auto-handoff-20261014.md`；
4. `/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/` 下最终直接 NVAPI 构建与验收日志；
5. 当前 `git status --short` 和 `git log --oneline --decorate -5`；以该命令显示的 HEAD 作为当前文档快照，功能合并提交固定为 `d8c9a78f2`。

目标已经确定：FastLLM 自己直接调用 `libnvidia-api.so.1` 的 NVAPI 设置 P-State；运行时不依赖 `nvidia-pstated`。不要把 GPL 项目源码链接或复制进 FastLLM 核心，也不要恢复外部 helper 作为必需依赖。

当前行为：

- `FASTLLM_PSTATE_ENABLE=1` 才启用；默认关闭；
- idle 使用 P-State 8，active 使用 16；
- 服务中间件在请求进入模型前同步恢复 active；
- `/metrics` 提供 `fastllm_requests_total`、`fastllm_active_requests` 和最近请求时间；
- `FASTLLM_PSTATE_REQUIRED=1` 在 NVAPI 或 `nvidia-smi` 不可用时失败关闭；
- 活动代次校验保护“请求通知”和后台 idle 轮询的竞态；
- 直接 NVAPI T1 和 Qwen3.8-27B-FP8 E2E 已通过；最终重构建后的验收证据在 `/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-final-acceptance/`，构建日志在 `/mnt/nvme/LLM/0925/logs/pstate-auto-20261014/merged-master-acceptance/final-build-retry-20261014.log`。

最新部署命令（生产空闲参数）：

```bash
CUDA_VISIBLE_DEVICES=0,1,2,3 \
PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 \
PYTHONPATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools \
LD_LIBRARY_PATH=/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014/tools/ftllm:$LD_LIBRARY_PATH \
FASTLLM_PSTATE_ENABLE=1 FASTLLM_PSTATE_REQUIRED=1 \
FASTLLM_PSTATE_GPUS=0,1,2,3 \
FASTLLM_PSTATE_NVAPI_LIB=/lib/x86_64-linux-gnu/libnvidia-api.so.1 \
FASTLLM_PSTATE_IDLE_TIMEOUT_S=1800 FASTLLM_PSTATE_CONFIRM_S=60 \
FASTLLM_PSTATE_POLL_S=5 FASTLLM_PSTATE_UTIL_THRESHOLD=5 \
/home/sy/miniconda3/envs/fastllm5/bin/python -B -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 --tp 0,1,2,3 \
  --gpu_mem_ratio 0.90 --kv_cache_dtype fp8_e4m3 \
  --prefix_cache false --speculative_algorithm off --max_batch 1 \
  --chunked_prefill_size 1024 --model_name Qwen3.8-27B-FP8-PStateAcceptance \
  --low_gpu_mem --host 127.0.0.1 --port 18082
```

验证时使用 `/mnt/nvme/LLM/0925/测试/prompt.txt`（15903922 bytes，mtime `2026-09-26 11:22:18.132254215 +0800`，GB18030 strict，SHA256 `3374356b160d51116578159403702246083b07d175541564dcab554ae763a890`），必须实时记录文件大小、mtime、SHA256、解码方式和字符范围。构建只用 `build`、日志只用 `logs`、不运行 147456/256000 长跑。若需要继续提交或合并，先按项目 git 提交技能隔离本功能文件，不能暂存或覆盖其他历史改动。
