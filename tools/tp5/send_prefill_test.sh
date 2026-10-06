#!/bin/bash
# 向已运行的 PP2 服务发预填充测试请求，并抓速度与 MTP 事件。
# 用法: bash send_prefill_test.sh [prompt文件] [max_tokens]
set -u
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
PROMPT="${1:-$ROOT/evidence/pp2-prefill-random200/prompt-random200.txt}"
MAXTOK="${2:-8}"
PORT=18100
STAMP="$(date -u +%Y%m%d-%H%M%S)"
OUT="$ROOT/evidence/pp2-prefill-random200/send-$STAMP"
mkdir -p "$OUT"
[ -f "$PROMPT" ] || { echo "缺 prompt: $PROMPT"; exit 2; }

# 找到服务日志（最近一次部署目录）
SRVLOG=$(ls -t "$ROOT"/evidence/pp2-deploy-tp4/*/server.log 2>/dev/null | head -1)
MARK=$(stat -c%s "$SRVLOG" 2>/dev/null || echo 0)
echo "prompt=$PROMPT  max_tokens=$MAXTOK"
echo "服务日志=$SRVLOG"
echo "本次起点偏移=$MARK"

/usr/bin/time -f "客户端墙钟: %e 秒" \
/home/sy/miniconda3/envs/fastllm6/bin/python -B - "$PROMPT" "$MAXTOK" "$OUT/response.json" <<'PY' 2>&1 | tee "$OUT/send.txt"
import json, sys, urllib.request, time
prompt=open(sys.argv[1],encoding="utf-8").read()
body={"model":"qwen38-8k-pp2","stream":False,"temperature":0,"top_p":1,"top_k":1,
      "repeat_penalty":1,"max_tokens":int(sys.argv[2]),
      "chat_template_kwargs":{"enable_thinking":False},
      "messages":[{"role":"user","content":prompt}]}
req=urllib.request.Request("http://127.0.0.1:18100/v1/chat/completions",
    data=json.dumps(body,ensure_ascii=False).encode(),
    headers={"Content-Type":"application/json"})
t0=time.monotonic()
with urllib.request.urlopen(req, timeout=1800) as r:
    d=json.load(r)
print("客户端耗时=%.3f s"%(time.monotonic()-t0))
print("usage:", json.dumps(d.get("usage",{}),ensure_ascii=False))
print("content:", repr(d["choices"][0]["message"]["content"][:80]))
open(sys.argv[3],"w",encoding="utf-8").write(json.dumps(d,ensure_ascii=False,indent=1))
PY

echo
echo "=== 服务端预填充计时（本次请求期间）==="
tail -c +$((MARK+1)) "$SRVLOG" 2>/dev/null | grep -aoE "\[Prompt\] [0-9]+ Tokens\..*tokens / s" | tail -5 | tee -a "$OUT/send.txt"
echo
echo "=== PP2 分段计时（本次请求期间）==="
tail -c +$((MARK+1)) "$SRVLOG" 2>/dev/null | grep -a "PP2 TIMING" | tail -5 | tee -a "$OUT/send.txt"
echo
echo "=== MTP 事件（本次请求期间）==="
tail -c +$((MARK+1)) "$SRVLOG" 2>/dev/null | grep -aoE "\[Qwen4 MTP\] verified drafts=[0-9]+ accepted=[0-9]+" | sort | uniq -c | tee -a "$OUT/send.txt"
echo
echo "证据: $OUT"
