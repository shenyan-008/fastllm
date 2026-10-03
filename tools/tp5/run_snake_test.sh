#!/bin/bash
# 用"写一个贪吃蛇"做端到端输出比对：启动锁定的服务（保活）→ 发请求 → 保存输出 → 停服务。
# 用法: bash run_snake_test.sh <标签>      输出落 evidence/pp2-load-speedup-20261002/snake/<标签>/
set -u
ROOT=/mnt/nvme/LLM/0925/fastllm-tp5-pp2
LABEL="${1:?用法: run_snake_test.sh <标签>}"
PORT=18100
OUT="$ROOT/evidence/pp2-load-speedup-20261002/snake/$LABEL"
mkdir -p "$OUT"
LOG="$OUT/server.log"
LOCK=$(ls -t "$ROOT"/evidence/pp2-deploy-locked/*/locked-command.sh 2>/dev/null | head -1)

# 用最近一次 --check-only 生成的锁定命令（内含门禁校验过的参数与 SHA）
if [ -z "$LOCK" ] || [ ! -f "$LOCK" ]; then echo "缺 $LOCK（先跑 deploy_pp2_locked.sh --check-only）"; exit 2; fi
grep -q "FASTLLM_LOAD_BULK_READ" "$LOCK" && echo "警告：锁定命令里出现了已回退的开关"

# ---- 十卡门禁（本实验要求：任何一张卡有显存/利用率/计算进程就拒绝启动）----
echo "[$(date '+%H:%M:%S')] 十卡门禁检查…"
BUSY=""
for w in 0 1 2 3 4 5 6 7 8 9; do
    line=$(nvidia-smi -i "$w" --query-gpu=memory.used,utilization.gpu --format=csv,noheader,nounits 2>/dev/null)
    mem=$(echo "$line" | cut -d, -f1 | tr -d ' ')
    util=$(echo "$line" | cut -d, -f2 | tr -d ' ')
    pids=$(nvidia-smi -i "$w" --query-compute-apps=pid --format=csv,noheader,nounits 2>/dev/null | tr '\n' ' ' | tr -d ' ')
    if [ "${mem:-1}" != "0" ] || [ "${util:-1}" != "0" ] || [ -n "${pids:-}" ]; then
        BUSY="$BUSY GPU$w(mem=${mem}MiB,util=${util}%,pid=${pids:-none})"
    fi
done
if [ -n "$BUSY" ]; then
    echo "  门禁未通过，拒绝启动（被占用：$BUSY）"
    echo "  等空闲后再跑；不停止、不修改任何其他进程。"
    exit 3
fi
echo "  OK：十卡全部空闲"

echo "[$(date '+%H:%M:%S')] 启动服务（$LABEL）…"
nohup bash -lc "cd $ROOT && bash $LOCK" > "$LOG" 2>&1 &
for i in $(seq 1 900); do
    grep -q '"stage":"ready"' "$LOG" 2>/dev/null && break
    sleep 2
done
if ! grep -q '"stage":"ready"' "$LOG" 2>/dev/null; then
    echo "启动失败：900s 内未就绪"; tail -5 "$LOG"; exit 1
fi
READY_MS=$(grep -aoE '"stage":"ready"[^}]*"elapsed_ms":[0-9]+' "$LOG" | grep -oE '[0-9]+$' | tail -1)
echo "[$(date '+%H:%M:%S')] 就绪，启动耗时 ${READY_MS} ms"

PROMPT="写一个贪吃蛇"
BODY=$(printf '{"model":"qwen38-8k-pp2","stream":false,"temperature":0,"top_p":1,"top_k":1,"repeat_penalty":1,"max_tokens":512,"chat_template_kwargs":{"enable_thinking":false},"messages":[{"role":"user","content":"%s"}]}' "$PROMPT")
echo "[$(date '+%H:%M:%S')] 发送请求：$PROMPT"
curl -s -m 900 -X POST "http://127.0.0.1:$PORT/v1/chat/completions" \
     -H 'Content-Type: application/json' -d "$BODY" > "$OUT/response.json"
echo "[$(date '+%H:%M:%S')] 收到响应 $(stat -c%s "$OUT/response.json") 字节"

# 记录本次实际用的库 SHA 与 MTP 事件
sha256sum "$ROOT/build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so" | cut -c1-64 > "$OUT/lib-sha.txt"
grep -aoE "\[Qwen4 MTP\] verified drafts=[0-9]+ accepted=[0-9]+" "$LOG" | sort | uniq -c > "$OUT/mtp-events.txt" || true
grep -aoE '"(prompt_tokens|completion_tokens|total_tokens)":[0-9]+' "$OUT/response.json" | tr '\n' ' ' > "$OUT/usage.txt"

echo "[$(date '+%H:%M:%S')] 停止服务"
P=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader | head -1)
[ -n "$P" ] && kill "$P" 2>/dev/null
sleep 4
nvidia-smi --query-compute-apps=pid --format=csv,noheader | head -1 | grep -q . && \
    { P2=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader | head -1); kill -9 "$P2" 2>/dev/null; }
echo "[$(date '+%H:%M:%S')] 完成；结果在 $OUT"
echo "  启动耗时: ${READY_MS} ms"
echo "  用量: $(cat "$OUT/usage.txt")"
echo "  MTP: $(cat "$OUT/mtp-events.txt" | tr '\n' ' ')"
echo "  回答前 200 字: $(grep -o '"content":"[^"]*"' "$OUT/response.json" | head -c 220)"
