> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

# 4K 预填充性能与 GPU 利用率定位进度（2026-10-21）

当前只有定位计时能力完成并构建；性能修复尚未完成。原始空转、GPU 100%↔0%、取消后 native 未退出及性能回退仍未完整闭环。

## 运行版本与构建版本必须分开

| 项目 | 当前证据 |
| --- | --- |
| 开发分支 | `feat/inference-per-second-status-20261020` |
| 新包代码 | `69e2576f9ae2756067001cba8a735dcf0fb9ea26`，只增加多模态预填充分块阶段计时 |
| 文档规则提交 | `06395657046c34ee757efccef18397b03bb8abb5`，后续新启动构建默认30线程 |
| 新包目录 | `/mnt/nvme/LLM/0925/build/feature-prefill-gap-20261021T053046573166Z/production` |
| 新包库 SHA256 | `a5a3aa7722ae9fd83766c74fb7264567816a8b2246f013b3dfcf0859c7ac32f6` |
| 新包构建核验完成 | 2026-10-21 14:15:04.405431（+08），SM75、诊断符号ON、166包内文件、101 Python文件、5 ABI、依赖齐全 |
| 新包实机范围 | 未部署；模型请求0；性能和GPU验收均未完成 |
| 当前后端 | 用户批准部署的 master `5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d` |
| 当前后端目录 | `/mnt/nvme/LLM/0925/build/master-rebuild-20261021T041505274202Z/production` |
| 当前后端 SHA256 | `06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba` |
| 当前进程 | 14:27（+08）只读核对 API51097 / 中文显示51098 / launcher51095，8080属于51097，maps和PYTHONPATH均指新master包 |
| 当前日志 | `logs/user-deploy-debugrepair-20261021T044933903270Z/` |
| 监控 | 4K实验监控已在13:00:37.835（+08）正常结束；当前未续开 |

新包最终产物以 `logs/feature-prefill-gap-20261021T053046573166Z/ARTIFACT-RESULT.json` 为准。初次无诊断符号构建的旧库 SHA 不是最终部署候选。运行master后端仅显示器沿用已核验的中文显示脚本；feature新包的显示器/Python/原生库均在自己的同一新目录。

## 已经实测到什么

证据完整保留在 `logs/master-single-c1-4k-20261021T045442285711Z/`；只有一个请求，单并发，未自动递增上下文。

- public request id：`fastllm-Qwen3.8-27B-FP8-97a38fb5b3a04c228c44c5e577a8a19a`。
- 输入来自 `测试/3.png` 和严格GB18030解析的 `测试/prompt.txt` 前缀，CPU及runtime均4096输入token，输出256，cached0 / missed4096；原始输入清单与SHA记录在该实验目录。
- HTTP200、SSE DONE、API ok仅表明本次请求完成；该版master未提供当前请求native_closed证据，不能扩大终态结论。
- native视觉3538.948ms与prefill分开；native prefill 4096 / 3.024127802s = **1354.440 tokens/s**；客户端首文本6.879815s，总10.960434s。
- 相对用户历史1600+参照，本次比1600低15.35%，约差0.464s；历史值并非同输入、缓存、编译条件的严格A/B，不下调目标，也不据此归因。
- `nvidia-smi -lms 200` 保存5741原始CSV行，请求窗口每GPU40次观察。GPU0–3各自0–100%，窗口均值51.625/46.95/51.5/51.975%；GPU4均值7.7%、最大21%。
- 前期目标卡近0与视觉准备重叠；prefill窗口仍观察到目标卡下降，GPU1在13:00:17.240为26%、13:00:18.337为2%，对应目标卡时钟1590MHz。
- NVML为驱动窗口统计，各GPU顺序读取，并非同一瞬时原子采样；均值不能冒充纯prefill利用率，更不能要求视觉/草稿阶段五卡都满载。

`RESULT.json passed=true` 是功能完成门禁，不是性能通过。没有同条件feature/master GPU A/B，不能声称已经排除本分支诊断锁、分配、回溯或容量采样导致的性能回退。

## 源码证据、限制与下一步

多模态prefill每2048token串行经历 target GPU0–3 forward → draft GPU4 append/末块proposal → 同token边界checkpoint → 下一块。存在跨设备及D2H同步拷贝；checkpoint要求target循环状态与DFlash状态属于同一边界，不能直接后台延后而破坏可复用快照。

串行结构和利用率下降已经分别得到源码/监控证据，**主要耗时段、唯一运行时根因及整个0.464s差额尚未测定**。新计时包用于对齐 target/draft/checkpoint 和GPU时间线，不能当成性能修复。

`69e2576f` 仅对真实debug请求每块增加6次host时钟读取、最多一个 `prefill_chunk_profile` 事件；off/user不读新增时钟，warmup不启用。`timing_scope=host_call_wall_without_added_cuda_sync`，无新CUDA同步、计算、调度、缓存所有权或原prefill速度口径改动。块总时长保留setup与调用间隙，子段不能被解释成独占GPU kernel时间。

CPU/T0已验证有界存储、禁用/非法时钟、顺序与间隙、en/zh user隐藏诊断以及raw/debug原值顺序；只能提前验证计时与投影正确性，GPU执行耗时和利用率不能用CPU探针证明，仍须获准后的4K实机抓取。

若用户审阅下面完整命令并批准替换服务，再核对当前服务是否有请求、按批准范围进行一次替换；若同时批准实测，则单并发、4096输入、最多256输出、单请求90s上限，GPU0–4在请求前到结束后15s持续落盘，不升8K/16K/32K。真实输入先记录路径/大小/mtime/SHA与编码。原4K输入已有缓存，先用CPU从同测试源不同范围构造输入，或如实报告复用；不清缓存、不改SSD目录，不用缓存命中结果比较MISS速度。

本次候选部署仍待用户看完整命令后确认，这是用户此前明确要求。已有master部署和一条4K测试的批准不能被写成此feature已部署/已验收。不自动续监控、循环部署、回退、重试或代发下一请求。

## 构建失败与产物事实

原目录已存在的初始化失败、两份worker的Python语法失败、直接编排JS解析失败均保留，均不能包装成编译成功。后续实际direct make成功时诊断符号最初OFF；发现与上次配置不一致后恢复ON并完成符号版构建、静态产物核验。以 `SYMBOL-BUILD-RESULT.json` / `ARTIFACT-RESULT.json` 最终收据为准；原始失败与初版产物收据不覆盖。

本轮已经启动的构建均按原36 jobs完成，没有中断。当前构建进程已退出。后续所有新启动构建使用 `make -j30` 或 `--parallel 30`，保持显式 `-DCMAKE_CUDA_ARCHITECTURES=75`；编译器父子进程峰值不等于make jobs。

## 待用户审阅的完整部署命令（尚未执行）

仅构建目录切换到上述feature新包，其余保留用户原命令。SSD仍为20261020，debug、中文user、TP0–3/draft4、GPU0–4与全部参数保持。脚本 `logs/feature-prefill-gap-20261021T053046573166Z/DEPLOY-COMMAND-FOR-REVIEW.sh` 通过 `bash -n` 和固定参数检查；SHA256 `3912f27e7e07a59b80ecc397ccd9bba68f881a8e534fc23a2b91ab212fab7ab5`。

```bash
cd /mnt/nvme/LLM/0925

FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/feature-prefill-gap-20261021T053046573166Z/production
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
  "$FASTLLM_BUILD/tools/ftllm/terminal_colorizer.py" \
  --mode user \
  --user-language zh \
  --user-log "$FASTLLM_RUN/user.log" \
  --log "$FASTLLM_RUN/server.log" \
  --raw-log "$FASTLLM_RUN/raw.log"
```

master保持5aeae878；57项 `evidence/ple-ssd-20261001/` 历史删除不恢复/暂存。原135K卡死、取消后native未返、泄漏、缓存失效和长期/并发回归仍未闭环；旧run证据继续从 [完整空转交接](inference-stall-handoff-20261021.md) 读取。
