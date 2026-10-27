> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **后续事实更新：此master包已获用户批准并部署，13:00完成一条4K单并发图文实测；下方“尚未部署/命令待确认”为12:27历史阶段。** 当前API51097、8080，master库06594ca4…cd176ba；本次prefill1354.440tokens/s，GPU目标卡利用率实际有下降，功能完成不等性能通过。实验监控13:00:37.835已结束。新feature计时包69e2576f已另目录构建但未部署/实测，详见 [最新定位进度](prefill-gap-diagnosis-20261021.md)。

> **2026-10-21 最新构建规则：从下一次新启动构建起，全部构建统一默认 30 线程（`make -j30` / `cmake --build ... --parallel 30`），已启动的构建按原配置继续，不因本次规则变更中断；后续新构建覆盖旧 36 线程及“必须吃满 CPU”要求，避免影响其他项目和服务。显式 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）和固定目录规范保持。本文旧阶段中的 `-j36` 及历史计划仅保留当时记录，不再作为后续执行依据；历史收据不改写。**

# master 全新构建与部署命令审阅（2026-10-21）

## 2026-10-21 master 全新构建完成，部署命令待确认

用户已要求新目录重建当前 master，并明确要求先展示完整部署命令、确认后才能部署。本轮构建完成，尚未部署，模型请求0；空转/GPU波动、取消后native不退出及性能回退仍未闭环。

master 固定为 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d。新构建 /mnt/nvme/LLM/0925/build/master-rebuild-20261021T041505274202Z/production；固定 master 归档到同根/source，排除历史evidence资产，未切换工作区，未恢复/暂存57项删除，未复用旧对象。2026-10-21 12:23:12.602677(+08)完成；SM75、make -j36 fastllm_tools、exit0、error:0、100% target，编译进程峰67。165个包内Python/资源文件逐字节一致，动态依赖无缺失。库SHA256：06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba。

证据 logs/master-rebuild-20261021T041505274202Z/BUILD-RESULT.json、build.log、configure.log、compiler-samples.jsonl、PACKAGED-FILES.json；本次仅构建/静态产物验收，不是模型启动、GPU稳定性或性能验收。

部署必须保留用户原命令：SSD/20261020、DIRECT_IO=0、OBSERVABILITY_MODE=debug、缓存环境/CLI均debug、TP0–3/draft4/GPU0–4、FP8、L2 16GiB、中文user及user/raw/server日志。此前助手自换SSD、debug改user、删中文参数的建议已作废；原始错误文件保留，纠正记录 PREVIOUS-COMMAND-RETRACTION.json。

纯master显示脚本缺少 --user-language/--user-log。待审命令保留全部参数：后端.so/Python使用新master包，仅独立显示器沿用现有最新脚本 build/debug-evidence-stall-ledger-repair-20261021-r1/production/tools/ftllm/terminal_colorizer.py；不混入feature后端。历史master raw的CPU回放exit0、中文user落盘，raw/server逐字节一致且无ANSI；仅此兼容范围通过。

完整待审命令 logs/master-rebuild-20261021T041505274202Z/DEPLOY-COMMAND-FOR-REVIEW.sh，bash -n与固定参数检查通过；尚未执行。必须展示命令并得到用户确认后再部署，不自动续监控或代发请求，旧两请求额度不复用。

```bash
cd /mnt/nvme/LLM/0925

FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/master-rebuild-20261021T041505274202Z/production
FASTLLM_COLORIZER=/mnt/nvme/LLM/0925/build/debug-evidence-stall-ledger-repair-20261021-r1/production/tools/ftllm/terminal_colorizer.py
FASTLLM_RUN="/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-$(date -u +%Y%m%dT%H%M%S%NZ)"

mkdir -p "$FASTLLM_RUN" \
  "$FASTLLM_BUILD/tmp" \
  "$FASTLLM_BUILD/cuda-cache" \
  "$FASTLLM_BUILD/triton-cache" \
  "$FASTLLM_BUILD/xdg-cache"

set -o pipefail
unset FASTLLM_ACTIVATE_NUMA FASTLLM_NUMA_THREADS FT_THREADS

CUDA_VISIBLE_DEVICES=0,1,2,3,4 \
CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONNOUSERSITE=1 \
PYTHONPATH="$FASTLLM_BUILD/tools" \
LD_LIBRARY_PATH="$FASTLLM_BUILD/tools/ftllm:/usr/local/cuda-13.4/lib64" \
FASTLLM_OBSERVABILITY_MODE=debug \
FASTLLM_PREFIX_CACHE_LOG_LEVEL=debug \
FASTLLM_PREFIX_CACHE_DIRECT_IO=0 \
FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 \
FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_DFLASH_DRAFT_DEVICE=4 \
FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
FASTLLM_PSTATE_ENABLE=1 \
FASTLLM_PSTATE_REQUIRED=1 \
TMPDIR="$FASTLLM_BUILD/tmp" \
CUDA_CACHE_PATH="$FASTLLM_BUILD/cuda-cache" \
TRITON_CACHE_DIR="$FASTLLM_BUILD/triton-cache" \
XDG_CACHE_HOME="$FASTLLM_BUILD/xdg-cache" \
/home/sy/miniconda3/envs/fastllm5/bin/python -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/20261020 \
  --prefix_cache_restore_policy always \
  --prefix_cache_log_level debug \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 16 \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  2>&1 | \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  "$FASTLLM_COLORIZER" \
  --mode user \
  --user-language zh \
  --user-log "$FASTLLM_RUN/user.log" \
  --log "$FASTLLM_RUN/server.log" \
  --raw-log "$FASTLLM_RUN/raw.log"
```
