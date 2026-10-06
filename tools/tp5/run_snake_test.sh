#!/bin/bash
# <标签> [锁定命令] [--record-long-reference | --long-reference 基线目录]
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
LABEL="${1:?缺少标签}"
[[ "$LABEL" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || exit 2
shift
if [ "$#" -gt 0 ] && [[ "$1" != --* ]]; then LOCK="$1"; shift
else LOCK=$(ls -t "$ROOT"/evidence/pp2-deploy-locked/*/locked-command.sh | head -1); fi
[[ "$LOCK" = /* ]] || LOCK="$ROOT/$LOCK"
[ -f "$LOCK" ] || exit 2
PY=/home/sy/miniconda3/envs/fastllm6/bin/python
CHECK="$ROOT/tools/tp5/validate_load_candidate.py"
BASE="${TP5_RUN_EVIDENCE_ROOT:-evidence/pp2-load-speedup-20261002/snake}"
[[ "$BASE" != /* && "$BASE" != *..* ]] || exit 2
OUT="$ROOT/$BASE/$LABEL"
[ ! -e "$OUT" ] || { echo "拒绝覆盖已有轮次：$OUT"; exit 2; }
cd "$ROOT"
"$PY" -B "$CHECK" gate || exit "$?"
mkdir -p "$ROOT/$BASE"
mkdir "$OUT"
RUN_PID=""
RUN_START=""
finish() {
    local code=$?
    trap - EXIT INT TERM
    if [ -n "$RUN_PID" ]; then
        "$PY" -B "$CHECK" cleanup --out "$OUT" --pid "$RUN_PID" --start "$RUN_START" || code=1
    fi
    exit "$code"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"$PY" -B "$CHECK" prepare --out "$OUT" --lock "$LOCK" "$@"
# 准备tokenizer后再次核对十卡全空；不改变服务参数。
"$PY" -B "$CHECK" gate || exit "$?"
nohup env FASTLLM_LOAD_TIMING=1 bash "$LOCK" > "$OUT/server.log" 2>&1 &
RUN_PID=$!
RUN_START=$("$PY" -B "$CHECK" identity --pid "$RUN_PID")
"$PY" -B "$CHECK" run --out "$OUT" --pid "$RUN_PID" --start "$RUN_START"
echo "完成：$OUT/report.json"
