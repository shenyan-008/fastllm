> **追问补充与更正已单独核验：[证据问答与45提交审计](snapshot-copy-repair-evidence-qa-20261021.md)，必须先读。** master用户后续有>=100K/复用/长输出（最大131521），并非只有助手4K；306.425ms是两个边界整个TryRecordPagedCache之和，不是纯linear D2H。两次旧包切换操作者/授权/退出信号未知，5613没有本AI线程现场；不复用GPU/T1授权。

# 新AI可直接读取的部署命令、输入与实测配方（2026-10-21）

本文件是 [最新完整交接](snapshot-copy-repair-handoff-20261021.md) 的操作附件。**现有数据和命令都在本机，先读取，不再向用户索要已给出的部署命令、模型路径、测试文件或证据。** 新的部署/实测授权仍按用户指定范围；本文件不构成执行授权，以下命令均未在本交接阶段执行。

## 1. 新修复包完整部署命令（GPU5–9、18081）

代码84af52607011ae7b05452725c9d20e58a795295f；库SHA de5a618203346d0ab8919a41928fe2e75a12bbfda747818272c4f6b3fd6fc1a9。原脚本 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/DEPLOY-COMMAND-FOR-REVIEW.sh`，脚本SHA `6775de0137599cf3518d8d5fd93fd7211b77af90150ed64542aedd6875e5f6f2`；下面逐字复制，bash-n通过。所有后端Python/原生库/显示器均来自同一新build。**保持当前0–4服务，不能把它自动停掉或改称master。**

```bash
cd /mnt/nvme/LLM/0925

FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/production
FASTLLM_RUN="/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-$(date -u +%Y%m%dT%H%M%S%NZ)"

mkdir -p "$FASTLLM_RUN" \
  "$FASTLLM_BUILD/tmp" \
  "$FASTLLM_BUILD/cuda-cache" \
  "$FASTLLM_BUILD/triton-cache" \
  "$FASTLLM_BUILD/xdg-cache"

set -o pipefail
unset FASTLLM_ACTIVATE_NUMA FASTLLM_NUMA_THREADS FT_THREADS

CUDA_VISIBLE_DEVICES=5,6,7,8,9 \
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
  --port 18081 \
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

## 2. 已有master包及完整对照部署命令

本节只为避免新AI找不到命令；**当前0–4运行旧debugrepair包，不是master，替换它仍须用户明确批准**。master构建已经存在，不需为找命令重新构建。master5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d；包build/master-rebuild-20261021T041505274202Z/production；库SHA06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba。

纯master的显示器缺少中文/user-log参数，所以下面仅独立显示器沿用已核验的显示脚本，后端Python/.so仍是master。命令源为旧已批准执行的DEPLOY-APPROVED.sh，本节仅把旧固定日志目录换成新的动态日志目录，避免覆盖历史；未执行。

```bash
cd /mnt/nvme/LLM/0925

FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/master-rebuild-20261021T041505274202Z/production
FASTLLM_COLORIZER=/mnt/nvme/LLM/0925/build/debug-evidence-stall-ledger-repair-20261021-r1/production/tools/ftllm/terminal_colorizer.py
FASTLLM_RUN="/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-master-control-$(date -u +%Y%m%dT%H%M%S%NZ)"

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

## 3. 测试数据完整路径与编码（均已核对存在）

- `/mnt/nvme/LLM/0925/测试/prompt.txt`：15903922字节，严格GB18030，SHA256 `3374356b160d51116578159403702246083b07d175541564dcab554ae763a890`。
- `/mnt/nvme/LLM/0925/测试/3.png`：1844081字节，SHA256 `1b06857d37bd06fbfd0a434763eb2a782f6b5fb010e767e9ccdb9621125052c7`，RGB1086×1448，原4K图文token清单含1530image tokens。
- 模型 `/mnt/nvme/Qwen/Qwen3.8-27B-FP8`，草稿 `/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2`，Python `/home/sy/miniconda3/envs/fastllm5/bin/python`；权重只读。
- CPU预处理器在新包 `tools/ftllm/qwen35_multimodal_native.py`；AutoTokenizer本地读取，不加载权重，`CUDA_VISIBLE_DEVICES=''`、TRANSFORMERS_OFFLINE=1、HF_HUB_OFFLINE=1、PYTHONDONTWRITEBYTECODE=1。

已有两份完整请求均是4096input/256max-output，文本在图前，stream=true、temperature0、thinking=false。**下面输入已跑过、可能命中缓存；不能把再次命中的结果冒充MISS，也不能为此清缓存或换SSD目录。**

| 角色 | 请求JSON | SHA256 | prompt.txt源字节范围 |
| --- | --- | --- | --- |
| candidate | `/mnt/nvme/LLM/0925/测试/feature-gpu5-9-c1-4k-20261021T064213882437Z/candidate/request-4k-image3.json` | `379ba07e6b4a0a3ec71370b667810b49ceaac7d666899af49e017c007f723121` | [15952, 23534] |
| control | `/mnt/nvme/LLM/0925/测试/feature-gpu5-9-c1-4k-20261021T064213882437Z/control/request-4k-image3.json` | `64065b829577d6240b1846c718b698ab68a58c65102f63ac11c29f58ee76fe36` | [31896, 39418] |

对应INPUT-MANIFEST、input-token-ids.json、selected-prompt-utf8.txt都在各自日志/测试子目录，完整来源大小/mtime/哈希/编码/网格/token搜索轨迹已保存。若后续要新的MISS输入，**新AI可在CPU上从同一prompt.txt不同已记录片段构造，保持4096tokens；无需向用户再要文件。** 沿用下节prepare_input.py算法，使用新的测试/日志目录并更新source_start_char，记录所有来源；不要直接重跑原路径覆盖文件。

## 4. 已有实测、监控脚本与必须适配的字段

历史脚本根：`/mnt/nvme/LLM/0925/logs/feature-gpu5-9-c1-4k-20261021T064213882437Z`。

- `candidate/prepare_input.py`、`control/prepare_input.py`：CPU精确4K构造，原unicode起点8192/16384；O=脚本父目录、I=测试/阶段名/角色，来源范围在各INPUT-MANIFEST，所有文件以x方式新建，不可在旧目录重跑。
- `candidate/run_one_request.py`、`control/run_one_request.py`：实际SSE逐事件时间戳、原始response、90秒socketdeadline、真实usage/requestID、原始服务日志起止偏移、15秒结束后观测，不自动重试。
- `gpu_monitor.py`：十卡原始NVML CSV+两服务/proc资源，`nvidia-smi -i 0,1,2,3,4,5,6,7,8,9 --query-gpu=timestamp,index,uuid,utilization.gpu,utilization.memory,memory.used,power.draw,clocks.sm --format=csv,noheader,nounits -lms 200`；八列，时间为本机+08，driver窗口/逐卡顺序，不是原子200ms。
- `run_pair.py`：candidate一次再control一次，助手总请求上限2、每侧1、最多256输出、4096输入、90s、15s后观测，监控只由该次实验拥有。
- **历史客户端含旧PID299295/51097、旧run路径、旧build断言，不能原样运行。** 新AI在新日志目录复制并更新实际API PID、端口、run、build、manifest；同时在第一条请求之前核对双方服务active/queued/native状态。此前仅查candidate而漏查master，导致全局单并发不满足，原错误不能继承。
- 授权前只读这些脚本即可；批准后本机准备完整新plan/输入SHA/请求预算/停止条件，不需要向用户索要实现命令。若任何一侧有外部请求，等待其结束，不取消、不抢跑，不把全局并发1只算成助手并发1。
- 不因4K成功自动升8K/16K/32K，不重跑147K/256K定位，不追加失败重试。任何已有功能passed/ready/CPU均不能写成性能通过。

## 5. 构建命令与已有产物

84af5260的新包已经完整编译成功，默认不要无源码变化再构建。如后续改代码获准构建，必须在build下新目录，按原配置显式SM75、diagnostic symbolsON和-j30；日志只logs。实际成功命令在 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/configure-LAUNCH.json`、make-LAUNCH.json与build_worker_v4.py，环境/全部CMake参数均已记。

```bash
cmake -S /mnt/nvme/LLM/0925/fastllm \
  -B /mnt/nvme/LLM/0925/build/<new-name>/production \
  -DCMAKE_CUDA_ARCHITECTURES=75 -DCUDA_ARCH=75 \
  -DUSE_CUDA=ON -DUSE_NUMAS=ON -DUSE_ROCM=OFF -DUSE_TFACC=OFF \
  -DUSE_MMAP=OFF -DUSE_SENTENCEPIECE=OFF -DPY_API=OFF \
  -DBUILD_CLI=OFF -DUNIT_TEST=OFF -DFASTLLM_DIAGNOSTIC_SYMBOLS=ON \
  -DCMAKE_CUDA_COMPILER=/usr/local/cuda-13.4/bin/nvcc \
  -DSQLite3_INCLUDE_DIR=/home/sy/miniconda3/include \
  -DSQLite3_LIBRARY=/home/sy/miniconda3/lib/libsqlite3.so
make -C /mnt/nvme/LLM/0925/build/<new-name>/production -j30 fastllm_tools
```

先查同目录无make，TMPDIR/cuda-cache/triton-cache/xdg-cache只在新build内；每个动作先logs/actions.jsonl+fsync。尖括号仅为下一次新目录占位，不可把它作为shell重定向执行。当前无需替换目录占位或启动新构建。

## 6. 证据与缺口自助索引

- 当前源码/包：`/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/SOURCE-CHECKPOINT.json`、SOURCE-MANIFEST.json、BUILD-RESULT.json、ARTIFACT-RESULT.json、PACKAGED-FILES.json、cpu-planner/RESULT.json、cpu-sanitized/RESULT.json。
- 最新长停顿：`/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/handoff-current/REQUEST-f2010a82-SUMMARY.json`及raw/user完整提取、LOG-SNAPSHOT-MANIFEST和固定原始前缀。2365文本请求不是4K图文；没有API/native终态、没有真实热PC，不向用户索要已保留的日志。
- 两侧实测：`/mnt/nvme/LLM/0925/logs/feature-gpu5-9-c1-4k-20261021T064213882437Z/FINAL-RESULT.json`、CONCURRENCY-REVIEW.json、RUNTIME-ANALYSIS.json、gpu-utilization-raw.csv、各response.sse、sse-events.jsonl、server-request-raw.log。
- master源码原有串行快照证据：`/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/MASTER-ORIGIN-REVIEW.json`，并非把所有回退归责master的依据。
- 各脚本/输入已由本轮核对存在；清单 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/handoff-current/OPERATIONS-INVENTORY.json`。后续现场变化先本机只读重核，不要求用户重复提供目录/命令。

实机修复仍未验收，旧长卡死、取消native不退出、泄漏、缓存失效和诊断回退均开放。后续若确有缺失的客户端SSE或新现场栈，这是尚未取得的证据，应明确区别于本机已有数据，不能假装已存在。
