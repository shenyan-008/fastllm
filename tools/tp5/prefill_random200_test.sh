#!/bin/bash
# ============================================================================
# 预填充测试：用 evidence/pp2-prefill-random200/prompt-random200.txt 做输入（200 行，5104 token）
# 锁死构建与环境（同 deploy_tp4_pp2_locked.sh），等就绪后发一次请求，
# 抓 [Prompt] N Tokens. Time. Speed. 并保存证据。
#
# 用法: bash prefill_random50_test.sh
# ============================================================================
set -u

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
PYTHON=/home/sy/miniconda3/envs/fastllm6/bin/python
BUILD_TOOLS="$ROOT/build-sm75/fastllm-defense/tools"
LIB="$BUILD_TOOLS/ftllm/libfastllm_tools.so"
MODEL=/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4
PROMPT="$ROOT/evidence/pp2-prefill-random200/prompt-random200.txt"
PORT=18100
GPUS="0,1,2,3,5,6,7,8"
PP_DEVICES='cuda:0,1,2,3;cuda:4,5,6,7'
MTP="${MTP:-3}"
MAXTOK="${MAXTOK:-8}"
CHUNK="${CHUNK:-4096}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
OUT="$ROOT/evidence/pp2-prefill-random50/run-$STAMP"
mkdir -p "$OUT"
log() { echo "$@" | tee -a "$OUT/run.txt"; }

[ -f "$PROMPT" ] || { echo "缺 prompt: $PROMPT"; exit 2; }

# ---- 门禁 ----
FAIL=0
for w in $(echo "$GPUS" | tr ',' ' '); do
    mem=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits -i "$w" | tr -d ' ')
    util=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits -i "$w" | tr -d ' ')
    pid=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits -i "$w" 2>/dev/null | tr -d ' \n')
    { [ "$mem" != "0" ] || [ "$util" != "0" ] || [ -n "$pid" ]; } && { log "GPU$w 非空闲 mem=$mem util=$util pid=$pid"; FAIL=1; }
done
others=$(ps -eo pid,args | grep -E "ftllm\.cli|ftllm\.server" | grep -v grep | awk -v me="$$" '$1!=me')
[ -n "$others" ] && { log "存在其他 ftllm 服务，拒绝"; FAIL=1; }
ss -ltn 2>/dev/null | grep -q ":$PORT " && { log "端口被占"; FAIL=1; }
[ "$FAIL" != "0" ] && { log "门禁未过，退出"; exit 3; }
log "门禁 OK：8 卡空闲、无其他 ftllm 服务、端口空闲"

export CUDA_VISIBLE_DEVICES=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader,nounits | tr -d ' ' \
  | awk -F, -v want="$GPUS" 'BEGIN{n=split(want,w,","); for(i=1;i<=n;i++) keep[w[i]]=1} keep[$1]{printf "%s%s",(c++?",":""),$2}')
export CUDA_DEVICE_ORDER=PCI_BUS_ID PYTHONPATH="$BUILD_TOOLS"
export PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
export TMPDIR="$ROOT/buildtmp/pp2-tp4-locked"
export HF_HOME="$ROOT/task-cache/huggingface" HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export FASTLLM_PP=1 FASTLLM_QWEN4_PP_DEVICES="$PP_DEVICES" FASTLLM_QWEN4_ENABLE_MTP="$MTP"
export NCCL_SHM_DISABLE=1 NCCL_P2P_DISABLE=0 NCCL_P2P_LEVEL=PHB NCCL_DEBUG=WARN

log "启动服务（TP4 8卡 mtp=$MTP）..."
nohup "$PYTHON" -B -m ftllm.cli server "$MODEL" \
  --tp 0,1,2,3,4,5,6,7 --atype float16 --low_gpu_mem --gpu_mem_ratio 0.9 \
  --kv_cache_dtype fp8_e4m3 --max_batch 1 --chunked_prefill_size 4096 --mtp "$MTP" \
  --ngram_device disk --max_context_length 8192 --tokens 8192 --prefix_cache false \
  --temperature 0 --top_p 1 --top_k 1 --repeat_penalty 1 \
  --enable_thinking false --startup-progress ndjson \
  --model_name qwen38-8k-pp2 --host 127.0.0.1 --port "$PORT" \
  > "$OUT/server.log" 2>&1 &
CHILD=$!
SERVER_PID=""
for i in $(seq 1 60); do
    SERVER_PID=$(pgrep -f "ftllm.cli server $MODEL" | head -1 || true)
    [ -n "$SERVER_PID" ] && break; sleep 1
done
log "server pid=${SERVER_PID:-未找到}"

log "等待就绪（最多 20 分钟，按真实时钟）..."
READY=0
WAIT_START=$(date +%s)
while [ $(( $(date +%s) - WAIT_START )) -lt 1200 ]; do
    grep -q "startup.ready" "$OUT/server.log" 2>/dev/null && { READY=1; break; }
    kill -0 "$CHILD" 2>/dev/null || { log "子进程退出"; break; }
    ELAPSED=$(( $(date +%s) - WAIT_START ))
    if [ "$ELAPSED" -gt 0 ] && [ $((ELAPSED % 60)) -lt 3 ]; then
        log "  [${ELAPSED}s] RSS=$(awk '/VmRSS/{printf "%.1f",$2/1024/1024}' /proc/$SERVER_PID/status 2>/dev/null)GiB"
    fi
    sleep 2
done
log "startup.ready=$READY"
[ "$READY" = "0" ] && { tail -25 "$OUT/server.log" | tee -a "$OUT/run.txt"; kill "$SERVER_PID" 2>/dev/null; exit 1; }

# ---- 主请求：随机 50 行预填充 ----
log ""
log "=== 预填充测试：随机 200 行(5104 token)，chunked_prefill_size=4096，max_tokens=$MAXTOK ==="
MARK=$(stat -c%s "$OUT/server.log")
T0=$(date +%s.%N)
"$PYTHON" -B - "$PROMPT" "$MAXTOK" "$OUT/response.json" <<'PY'
import json, sys, urllib.request, time
prompt = open(sys.argv[1], encoding="utf-8").read()
body = {"model":"qwen38-8k-pp2","stream":False,"temperature":0,"top_p":1,"top_k":1,
        "repeat_penalty":1,"max_tokens":int(sys.argv[2]),
        "chat_template_kwargs":{"enable_thinking":False},
        "messages":[{"role":"user","content":prompt}]}
req = urllib.request.Request("http://127.0.0.1:18100/v1/chat/completions",
    data=json.dumps(body, ensure_ascii=False).encode(),
    headers={"Content-Type":"application/json"})
t0=time.monotonic()
try:
    with urllib.request.urlopen(req, timeout=1800) as r:
        data=json.load(r)
    print("wall_seconds=%.3f" % (time.monotonic()-t0))
    print("usage:", json.dumps(data.get("usage",{}), ensure_ascii=False))
    print("content:", repr(data["choices"][0]["message"]["content"][:120]))
    open(sys.argv[3],"w",encoding="utf-8").write(json.dumps(data, ensure_ascii=False, indent=1))
except Exception as e:
    print("REQUEST_FAIL:", repr(e))
PY
T1=$(date +%s.%N)
log "客户端侧总耗时: $(awk -v a=$T0 -v b=$T1 'BEGIN{printf "%.3f", b-a}') 秒"

log ""
log "=== 服务端预填充计时（本次请求期间）==="
tail -c +$((MARK+1)) "$OUT/server.log" | grep -aE "\[Prompt\]|tokens / s|Time:" | tee -a "$OUT/run.txt"

log ""
log "=== MTP 事件（本次请求期间）==="
tail -c +$((MARK+1)) "$OUT/server.log" | grep -aoE "\[Qwen4 MTP\] verified drafts=[0-9]+ accepted=[0-9]+" | sort | uniq -c | tee -a "$OUT/run.txt"

log ""
log "=== 停止本脚本启动的服务 ==="
kill "$SERVER_PID" 2>/dev/null || true
sleep 3
kill -0 "$SERVER_PID" 2>/dev/null && kill -9 "$SERVER_PID" 2>/dev/null || true
log "证据目录: $OUT"
