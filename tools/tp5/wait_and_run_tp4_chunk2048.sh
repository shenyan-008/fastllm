#!/bin/bash
# ============================================================================
# 等卡 + 启动：轮询门禁，目标卡一空立刻用 TP4(0-3/5-8) + chunk 2048 + mtp 3 部署
# 用法: bash wait_and_run_tp4_chunk2048.sh
# 规则: 只检查本次要用的 8 卡；非空闲就等，绝不碰别人的进程。
# ============================================================================
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
GPUS="0,1,2,3,5,6,7,8"
LOG="$ROOT/logs/wait-run-tp4-chunk2048.log"
mkdir -p "$ROOT/logs"
say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }

check_free() {
    local busy=0
    for w in $(echo "$GPUS" | tr ',' ' '); do
        mem=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits -i "$w" 2>/dev/null | tr -d ' ')
        util=$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits -i "$w" 2>/dev/null | tr -d ' ')
        [ "${mem:-x}" = "0" ] && [ "${util:-x}" = "0" ] || busy=1
    done
    pid=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader -i "$GPUS" 2>/dev/null | tr -d ' \n')
    [ -n "$pid" ] && busy=1
    return $busy
}

say "开始等卡：需要 GPU $GPUS 全部空闲"
ROUND=0
while true; do
    ROUND=$((ROUND+1))
    if check_free; then
        say "目标 8 卡已全部空闲（第 $ROUND 次检查）"
        break
    fi
    if [ $((ROUND % 10)) = 1 ]; then
        say "第 $ROUND 次检查：仍在被占 -> $(nvidia-smi --query-gpu=index,memory.used --format=csv,noheader | tr '\n' ' ')"
    fi
    sleep 30
done

say "启动部署：TP4 0-3/5-8，chunk 2048，mtp 3"
cd "$ROOT"
MTP=3 bash tools/tp5/deploy_tp4_chunk2048.sh >> "$LOG" 2>&1
say "部署脚本退出码=$?"
say "证据见 evidence/pp2-deploy-tp4/<时间戳>/"
