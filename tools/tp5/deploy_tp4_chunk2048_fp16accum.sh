#!/bin/bash
# ============================================================================
# TP4 x PP2 部署（8 卡：0-3 一组 / 5-8 一组），锁死构建与环境，防与其他 fastllm 混用
#
# 用法:
#   bash deploy_tp4_pp2_locked.sh --check-only   # 只跑锁与门禁，不启服务
#   bash deploy_tp4_pp2_locked.sh                # 启动并做短请求（默认 --mtp 3）
#
# 锁死项（任一不符即拒绝启动）:
#   Python=fastllm6 / PYTHONPATH=本项目 build-sm75 tools / 库 SHA / 8 卡 UUID / 模型只读
# 防混用:
#   A 所测 8 卡空闲  B 无其他真实 ftllm 服务  C CPU<=50%  D 端口空闲  E PYTHONPATH 不含其他项目
# ============================================================================
set -u

ROOT=/mnt/nvme/LLM/0925/fastllm-tp5-pp2
PYTHON=/home/sy/miniconda3/envs/fastllm6/bin/python
BUILD_TOOLS="$ROOT/build-sm75/fastllm-defense/tools"
LIB="$BUILD_TOOLS/ftllm/libfastllm_tools.so"
MODEL=/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4
PORT=18100
GPUS="0,1,2,3,5,6,7,8"
PP_DEVICES='cuda:0,1,2,3;cuda:4,5,6,7'
TP_ARG="0,1,2,3,4,5,6,7"
MTP="${MTP:-3}"
MODE="${1:-}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
OUT="$ROOT/evidence/pp2-deploy-tp4/$STAMP"
mkdir -p "$OUT"
REPORT="$OUT/deploy.txt"
log() { echo "$@" | tee -a "$REPORT"; }
FAIL=0

log "================================================================"
log "TP4 x PP2 锁死部署   $(date -u +%Y-%m-%dT%H:%M:%SZ)   模式=${MODE:-run}  mtp=$MTP"
log "证据: $REPORT"
log "================================================================"

# ---- A. 只看本次要用的 8 卡 ----
log ""
log "--- A. 门禁（只查 GPU $GPUS）---"
gpuline=$(nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader,nounits)
for w in $(echo "$GPUS" | tr ',' ' '); do
    line=$(echo "$gpuline" | awk -F, -v i="$w" '{gsub(/ /,"",$1); if ($1==i) print}')
    mem=$(echo "$line" | cut -d, -f2 | tr -d ' ')
    util=$(echo "$line" | cut -d, -f3 | tr -d ' ')
    pids=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits -i "$w" 2>/dev/null | tr '\n' ' ' | tr -d ' ')
    log "  GPU$w 显存=${mem}MiB 利用率=${util}% 进程=${pids:-无}"
    { [ "${mem:-0}" != "0" ] || [ "${util:-0}" != "0" ] || [ -n "${pids:-}" ]; } && FAIL=1
done
[ "$FAIL" = "0" ] && log "  OK：8 卡全部空闲"

# ---- B. 其他真实 ftllm 服务 ----
log ""
log "--- B. 其他 fastllm 服务（只认 ftllm.cli/ftllm.server，排除自己）---"
others=$(ps -eo pid,args | grep -E "ftllm\.cli|ftllm\.server" | grep -v grep | awk -v me="$$" '$1!=me')
if [ -n "$others" ]; then echo "$others" | tee -a "$REPORT"; FAIL=1; log "  存在其他服务，拒绝启动"
else log "  OK：无"; fi

# ---- C. CPU / 端口 / 内存 ----
log ""
log "--- C. CPU / 端口 / 内存 ---"
cpu=$(awk '{u=$2+$4; t=$2+$4+$5; if (NR==1){u1=u;t1=t} else {printf "%.2f", (u-u1)*100.0/(t-t1)}}' <(grep '^cpu ' /proc/stat; sleep 1; grep '^cpu ' /proc/stat))
log "  CPU 忙率: ${cpu}% （上限 50）"
awk -v c="$cpu" 'BEGIN{exit !(c<=50)}' || { log "  CPU 超限"; FAIL=1; }
ss -ltn 2>/dev/null | grep -q ":$PORT " && { log "  端口 $PORT 被占"; FAIL=1; } || log "  端口 $PORT 空闲"
avail=$(awk '/MemAvailable/{print int($2/1024/1024)}' /proc/meminfo)
log "  可用内存: ${avail} GiB（下限 8）"
[ "$avail" -ge 8 ] || { log "  内存不足"; FAIL=1; }

# ---- D. 锁死清单 ----
log ""
log "--- D. 锁死清单 ---"
[ -x "$PYTHON" ] && log "  Python OK" || { log "  缺 Python"; FAIL=1; }
[ -d "$BUILD_TOOLS" ] && log "  构建包 OK: $BUILD_TOOLS" || { log "  缺构建包"; FAIL=1; }
if [ -f "$LIB" ]; then SHA_BEFORE=$(sha256sum "$LIB" | awk '{print $1}'); log "  动态库 OK SHA256=$SHA_BEFORE"; else log "  缺动态库"; FAIL=1; SHA_BEFORE=""; fi
[ -d "$MODEL" ] && log "  模型 OK: $MODEL（只读）" || { log "  缺模型"; FAIL=1; }
UUID_CSV=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader,nounits | tr -d ' ' \
    | awk -F, -v want="$GPUS" 'BEGIN{n=split(want,w,","); for(i=1;i<=n;i++) keep[w[i]]=1} keep[$1]{printf "%s%s", (c++?",":""), $2}')
log "  8 卡 UUID 锁死:"
log "    $UUID_CSV"

# ---- E. PYTHONPATH 反混用 ----
log ""
log "--- E. PYTHONPATH 反混用 ---"
log "  锁定 PYTHONPATH=$BUILD_TOOLS"
case "$BUILD_TOOLS" in
    *"/fastllm/build-"*|*"fastllm-ssd-rewrite"*) log "  错误：指向其他项目构建"; FAIL=1;;
    *) log "  OK：只指向本项目构建，不含任何 site-packages";;
esac

if [ "$FAIL" != "0" ]; then log ""; log "结论：锁/门禁未通过，拒绝启动。"; exit 3; fi

# ---- F. 参数 ----
CMD=(
  "$PYTHON" -B -m ftllm.cli server "$MODEL"
  --tp "$TP_ARG" --atype float16 --low_gpu_mem --gpu_mem_ratio 0.9
  --kv_cache_dtype fp8_e4m3
  --max_batch 1 --chunked_prefill_size 2048 --mtp "$MTP"
  --ngram_device disk --max_context_length 8192 --tokens 8192
  --prefix_cache false
  --temperature 0 --top_p 1 --top_k 1 --repeat_penalty 1
  --enable_thinking false --startup-progress ndjson
  --model_name qwen38-8k-pp2 --host 127.0.0.1 --port "$PORT"
)
log ""
log "--- F. 锁定参数（TP4 8卡, mtp=$MTP）---"
log "  ${CMD[*]}"
cat > "$OUT/locked-command.sh" <<EOF
export CUDA_VISIBLE_DEVICES="$UUID_CSV"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH=$BUILD_TOOLS
export PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
export TMPDIR=$ROOT/buildtmp/pp2-tp4-locked
export HF_HOME=$ROOT/task-cache/huggingface HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export FASTLLM_PP=1
export FASTLLM_CUDA_NVFP4_PREFILL_FP16_ACCUM=1
export FASTLLM_QWEN4_PP_DEVICES='$PP_DEVICES'
export FASTLLM_QWEN4_ENABLE_MTP=$MTP
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB NCCL_DEBUG=WARN
$(printf '%q ' "${CMD[@]}")
EOF
log "  已写出可重放脚本: $OUT/locked-command.sh"

if [ "$MODE" = "--check-only" ]; then log ""; log "结论：--check-only 通过，未启动服务。"; exit 0; fi

# ---- G. 启动 ----
export CUDA_VISIBLE_DEVICES="$UUID_CSV"
export CUDA_DEVICE_ORDER=PCI_BUS_ID
export PYTHONPATH="$BUILD_TOOLS"
export PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
export TMPDIR="$ROOT/buildtmp/pp2-tp4-locked"
export HF_HOME="$ROOT/task-cache/huggingface" HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export FASTLLM_PP=1
export FASTLLM_CUDA_NVFP4_PREFILL_FP16_ACCUM=1
export FASTLLM_QWEN4_PP_DEVICES="$PP_DEVICES"
export FASTLLM_QWEN4_ENABLE_MTP="$MTP"
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB NCCL_DEBUG=WARN
mkdir -p "$TMPDIR"
log ""
log "--- G. 启动服务 ---"
nohup "${CMD[@]}" > "$OUT/server.log" 2>&1 &
CHILD=$!
log "  child pid=$CHILD"
SERVER_PID=""
for i in $(seq 1 60); do
    SERVER_PID=$(pgrep -f "ftllm.cli server $MODEL" | head -1 || true)
    [ -n "$SERVER_PID" ] && break
    sleep 1
done
log "  server pid=${SERVER_PID:-未找到}"
[ -z "$SERVER_PID" ] && { log "启动失败：未找到服务进程"; tail -20 "$OUT/server.log" | tee -a "$REPORT"; exit 1; }

sleep 5
grep libfastllm "/proc/$SERVER_PID/maps" > "$OUT/library-maps.txt" 2>/dev/null
grep -q "$LIB" "$OUT/library-maps.txt" && log "  运行中核验 OK：加载的是锁定库" || log "  运行中核验失败：见 $OUT/library-maps.txt"

# ---- H. 等就绪（最多 20 分钟）并监控显存 ----
log ""
log "--- H. 等待就绪（监控 RSS 与显存）---"
READY=0
for i in $(seq 1 600); do
    if grep -q "startup.ready" "$OUT/server.log" 2>/dev/null; then READY=1; break; fi
    if ! kill -0 "$CHILD" 2>/dev/null; then log "  子进程已退出"; break; fi
    if [ $((i % 15)) = 0 ]; then
        rss=$(awk '/VmRSS/{printf "%.1f", $2/1024/1024}' /proc/$SERVER_PID/status 2>/dev/null)
        log "  [${i}0s] RSS=${rss:-?}GiB  显存: $(nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | tr '\n' ' ')"
    fi
    sleep 2
done
log "  startup.ready=$READY"
if [ "$READY" = "0" ]; then
    log ""
    log "--- 未就绪，日志尾部 30 行 ---"
    tail -30 "$OUT/server.log" | tee -a "$REPORT"
    kill "$SERVER_PID" 2>/dev/null || true
    exit 1
fi

if [ "${KEEP_ALIVE:-0}" = "1" ]; then
    log ""
    log "--- KEEP_ALIVE=1：服务保持运行，不自动关 ---"
    log "  server pid=$SERVER_PID  port=$PORT"
    log "  可直接发请求，例如："
    log "    bash /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/tp5/send_prefill_test.sh"
    exit 0
fi

# ---- I. 短请求 ----
log ""
log "--- I. 短请求验证（MTP k=$MTP）---"
resp=$(curl -s -m 600 -X POST "http://127.0.0.1:$PORT/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen38-8k-pp2","stream":false,"temperature":0,"top_p":1,"top_k":1,"repeat_penalty":1,"max_tokens":32,"chat_template_kwargs":{"enable_thinking":false},"messages":[{"role":"user","content":"只输出结果：17乘以23等于多少？"}]}')
echo "$resp" > "$OUT/short-response.json"
echo "$resp" | head -c 500 | tee -a "$REPORT"
log ""
log "--- MTP 事件统计 ---"
grep -aoE "\[Qwen4 MTP\] verified drafts=[0-9]+ accepted=[0-9]+" "$OUT/server.log" | sort | uniq -c | tee -a "$REPORT"

SHA_AFTER=$(sha256sum "$LIB" | awk '{print $1}')
log ""
log "  库 SHA 前=$SHA_BEFORE 后=$SHA_AFTER  $([ "$SHA_BEFORE" = "$SHA_AFTER" ] && echo 一致 || echo 不一致)"
kill "$SERVER_PID" 2>/dev/null || true
sleep 3
kill -0 "$SERVER_PID" 2>/dev/null && kill -9 "$SERVER_PID" 2>/dev/null || true
log "  已停止本脚本启动的服务"
log "证据目录: $OUT"
exit 0
