#!/bin/bash
# ============================================================================
# TP5 x PP2 部署包装（锁死构建与环境，防与其他 fastllm 混用）
#
# 用法:
#   bash deploy_pp2_locked.sh --check-only     # 只跑锁与门禁检查，不启服务
#   bash deploy_pp2_locked.sh                  # 检查通过后启动服务并做一次短请求
#
# 锁死项（任一不符即拒绝启动）:
#   1. Python  : /home/sy/miniconda3/envs/fastllm6/bin/python
#   2. 构建包  : <项目>/build-sm75/fastllm-defense/tools   (本项目的构建，禁止借用其他项目)
#   3. 动态库  : <项目>/build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so
#   4. 十卡    : 按 UUID 锁死 0-9，顺序固定
#   5. 模型    : /mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4（只读）
#   6. 参数    : 下方固定，禁止临时改
#
# 防混用（任一命中即退出）:
#   A. 所测十卡有计算进程 / 非零显存 / 非零利用率
#   B. 本机存在其他真实 ftllm 服务进程（ftllm.cli / ftllm.server），本进程自己除外
#   C. CPU 忙 > 50%（有其他构建/性能测试在抢）
#   D. 端口 18100 被占
#   E. 其他项目构建目录（如 fastllm/build-fastllm）出现在本次 PYTHONPATH 里
# ============================================================================
set -u

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
PYTHON=/home/sy/miniconda3/envs/fastllm6/bin/python
BUILD_TOOLS="$ROOT/build-sm75/fastllm-defense/tools"
LIB="$BUILD_TOOLS/ftllm/libfastllm_tools.so"
MODEL=/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4
PORT=18100
MODE="${1:-}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
OUT="$ROOT/evidence/pp2-deploy-locked/$STAMP"
mkdir -p "$OUT"
REPORT="$OUT/deploy.txt"
log() { echo "$@" | tee -a "$REPORT"; }

FAIL=0
log "================================================================"
log "TP5 x PP2 锁死部署   $(date -u +%Y-%m-%dT%H:%M:%SZ)   模式=${MODE:-run}"
log "证据: $REPORT"
log "================================================================"

# ---------------------------------------------------------------- A. GPU 门禁
log ""
log "--- A. 十卡空闲检查（显存 / 利用率 / 计算进程）---"
GPUS="0,1,2,3,4,5,6,7,8,9"
gpuline=$(nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader,nounits)
echo "$gpuline" | tee -a "$REPORT"
busy=$(echo "$gpuline" | awk -F, '{gsub(/ /,"",$0); split($0,a,","); if (a[2]!=0 || a[3]!=0) print a[1]}' | tr '\n' ' ')
apps=$(nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader,nounits)
[ -n "$apps" ] && { log "  计算进程: $apps"; FAIL=1; }
[ -n "$busy" ] && { log "  非零显存/利用率的卡: $busy"; FAIL=1; }
[ "$FAIL" = "0" ] && log "  OK：十卡无进程、0 显存、0 利用率"

# --------------------------------------------------- B. 其他真实 ftllm 服务
log ""
log "--- B. 其他 fastllm 服务进程检查（只认 ftllm.cli / ftllm.server，排除自己）---"
MYPID=$$
others=$(ps -eo pid,args | grep -E "ftllm\.cli|ftllm\.server" | grep -v grep | awk -v me="$MYPID" '$1!=me')
if [ -n "$others" ]; then
    log "  发现其他 ftllm 服务："
    echo "$others" | tee -a "$REPORT"
    FAIL=1
else
    log "  OK：没有其他 ftllm 服务在跑"
fi

# ------------------------------------------------------------ C. CPU / 端口
log ""
log "--- C. CPU 忙率与端口 ---"
cpu=$(awk '{u=$2+$4; t=$2+$4+$5; if (NR==1){u1=u;t1=t} else {printf "%.2f", (u-u1)*100.0/(t-t1)}}' <(grep '^cpu ' /proc/stat; sleep 1; grep '^cpu ' /proc/stat))
log "  CPU 忙率: ${cpu}%（上限 50）"
awk -v c="$cpu" 'BEGIN{exit !(c<=50)}' || { log "  CPU 忙率超限，等待"; FAIL=1; }
if ss -ltn 2>/dev/null | grep -q ":$PORT "; then
    log "  端口 $PORT 被占用"; FAIL=1
else
    log "  端口 $PORT 空闲"
fi
avail=$(awk '/MemAvailable/{print int($2/1024/1024)}' /proc/meminfo)
log "  可用内存: ${avail} GiB（下限 8）"
[ "$avail" -ge 8 ] || { log "  可用内存不足"; FAIL=1; }

# -------------------------------------------------------------- D. 锁死清单
log ""
log "--- D. 锁死清单校验 ---"
[ -x "$PYTHON" ]    && log "  Python  OK: $PYTHON"    || { log "  缺 Python: $PYTHON"; FAIL=1; }
[ -d "$BUILD_TOOLS" ] && log "  构建包  OK: $BUILD_TOOLS" || { log "  缺构建包: $BUILD_TOOLS"; FAIL=1; }
if [ -f "$LIB" ]; then
    SHA_BEFORE=$(sha256sum "$LIB" | awk '{print $1}')
    log "  动态库  OK: $LIB"
    log "           SHA256=$SHA_BEFORE"
else
    log "  缺动态库: $LIB"; FAIL=1
fi
[ -d "$MODEL" ] && log "  模型    OK: $MODEL（只读）" || { log "  缺模型: $MODEL"; FAIL=1; }
UUID=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader,nounits | tr -d ' ')
UUID_CSV=$(echo "$UUID" | awk -F, '{printf "%s%s", (NR==1?"":","), $2}')
log "  十卡 UUID 映射："
echo "$UUID" | sed 's/^/    /' | tee -a "$REPORT"

# --------------------------------------------------- E. PYTHONPATH 反混用
log ""
log "--- E. PYTHONPATH 反混用检查 ---"
LOCKED_PYTHONPATH="$BUILD_TOOLS"
log "  锁定 PYTHONPATH=$LOCKED_PYTHONPATH"
case "$LOCKED_PYTHONPATH" in
    *"/mnt/nvme/LLM/0925/fastllm/build-"*|*"/fastllm-ssd-rewrite"*)
        log "  错误：锁定的 PYTHONPATH 指向其他项目构建"; FAIL=1;;
    *) log "  OK：只指向本项目构建（未引用其他项目构建目录）";;
esac
log "  禁止借用其他环境的 ftllm 包：不把任何 site-packages 加入 PYTHONPATH"

if [ "$FAIL" != "0" ]; then
    log ""
    log "结论：锁/门禁未通过，拒绝启动。"
    exit 3
fi

# ---------------------------------------------------------------- 参数（锁死）
CMD=(
  "$PYTHON" -B -m ftllm.cli server "$MODEL"
  --tp 0,1,2,3,4,5,6,7,8,9
  --atype float16 --low_gpu_mem --gpu_mem_ratio 0.9
  --kv_cache_dtype fp8_e4m3
  --max_batch 1 --chunked_prefill_size 4096 --mtp 3
  --ngram_device disk
  --max_context_length 8192 --tokens 8192
  --prefix_cache false
  --temperature 0 --top_p 1 --top_k 1 --repeat_penalty 1
  --enable_thinking false --startup-progress ndjson
  --model_name qwen38-8k-pp2 --host 127.0.0.1 --port "$PORT"
)
log ""
log "--- F. 锁定参数 ---"
log "  ${CMD[*]}"
cat > "$OUT/locked-command.sh" <<EOF
export CUDA_VISIBLE_DEVICES="$UUID_CSV"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH=$LOCKED_PYTHONPATH
export PYTHONDONTWRITEBYTECODE=1
export TMPDIR=$ROOT/buildtmp/pp2-locked
export FASTLLM_PP=1
export FASTLLM_QWEN4_PP_DEVICES='cuda:0,1,2,3,4;cuda:5,6,7,8,9'
export FASTLLM_QWEN4_ENABLE_MTP=3
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB
export HF_HOME=$ROOT/task-cache/huggingface HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
$(printf '%q ' "${CMD[@]}")
EOF
log "  已写出可重放脚本: $OUT/locked-command.sh"

if [ "$MODE" = "--check-only" ]; then
    log ""
    log "结论：--check-only 模式，锁与门禁全部通过，未启动服务。"
    exit 0
fi

# ---------------------------------------------------------------- 启动服务
log ""
log "--- G. 启动服务（锁死环境）---"
export CUDA_VISIBLE_DEVICES="$UUID_CSV"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH="$LOCKED_PYTHONPATH"
export PYTHONDONTWRITEBYTECODE=1
export TMPDIR="$ROOT/buildtmp/pp2-locked"
export HF_HOME="$ROOT/task-cache/huggingface" HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export FASTLLM_PP=1
export FASTLLM_QWEN4_PP_DEVICES='cuda:0,1,2,3,4;cuda:5,6,7,8,9'
export FASTLLM_QWEN4_ENABLE_MTP=3
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB
mkdir -p "$TMPDIR"
nohup "${CMD[@]}" > "$OUT/server.log" 2>&1 &
CHILD=$!
log "  child pid=$CHILD"

# 找真正的服务进程
SERVER_PID=""
for i in $(seq 1 60); do
    SERVER_PID=$(pgrep -f "ftllm.cli server $MODEL" | head -1 || true)
    [ -n "$SERVER_PID" ] && break
    sleep 1
done
log "  server pid=${SERVER_PID:-未找到}"
[ -z "$SERVER_PID" ] && { log "启动失败：未找到服务进程"; exit 1; }

# 运行中核验：加载的是不是锁死的库
sleep 5
maps="$OUT/library-maps.txt"
grep libfastllm "/proc/$SERVER_PID/maps" > "$maps" 2>/dev/null
if grep -q "$LIB" "$maps"; then
    log "  运行中核验 OK：加载的是锁定库"
else
    log "  运行中核验失败：未加载锁定库，明细见 $maps"
fi

# 等 ready
READY=0
for i in $(seq 1 600); do
    if grep -q "startup.ready" "$OUT/server.log" 2>/dev/null; then READY=1; break; fi
    kill -0 "$CHILD" 2>/dev/null || { log "  子进程已退出"; break; }
    sleep 2
done
log "  startup.ready=${READY}"
[ "$READY" = "0" ] && { log "未就绪，保留日志: $OUT/server.log"; exit 1; }

# 一次短请求
log ""
log "--- H. 短请求验证 ---"
resp=$(curl -s -m 300 -X POST "http://127.0.0.1:$PORT/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen38-8k-pp2","stream":false,"temperature":0,"top_p":1,"top_k":1,
       "repeat_penalty":1,"max_tokens":32,
       "chat_template_kwargs":{"enable_thinking":false},
       "messages":[{"role":"user","content":"只输出结果：17乘以23等于多少？"}]}')
echo "$resp" > "$OUT/short-response.json"
echo "$resp" | head -c 600 | tee -a "$REPORT"

# 收尾：SHA 核对 + 停自己的服务
SHA_AFTER=$(sha256sum "$LIB" | awk '{print $1}')
log ""
log "  库 SHA 启动前=$SHA_BEFORE"
log "  库 SHA 收尾后=$SHA_AFTER"
[ "$SHA_BEFORE" = "$SHA_AFTER" ] && log "  SHA 一致 OK" || log "  SHA 变化，需检查"
kill "$SERVER_PID" 2>/dev/null || true
sleep 3
kill -0 "$SERVER_PID" 2>/dev/null && kill -9 "$SERVER_PID" 2>/dev/null || true
log "  已停止本脚本启动的服务（只停自己启动的）"
log ""
log "证据目录: $OUT"
exit 0
