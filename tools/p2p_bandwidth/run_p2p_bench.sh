#!/bin/bash
# Run the peer bandwidth probe for every pair in its own process, so no card
# ever needs more than one peer mapping, and file the results as evidence.
set -u
cd "$(dirname "$0")"

OUT="run-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
BIN="$OUT/p2p_bandwidth"
LOG="$OUT/p2p.log"

echo "building probe" | tee -a "$LOG"
nvcc -O3 -arch=sm_75 -o "$BIN" p2p_bandwidth.cu >>"$LOG" 2>&1 || {
    echo "BUILD_FAILED" | tee -a "$LOG"
    exit 1
}

PAIRS="0:1 1:0 0:2 0:4 5:6 6:5 5:9 0:5 5:0 4:9 9:4"
: >"$OUT/pairs.jsonl"
for pair in $PAIRS; do
    src="${pair%%:*}"
    dst="${pair##*:}"
    echo "=== pair $src -> $dst ===" | tee -a "$LOG"
    "$BIN" --src "$src" --dst "$dst" --bytes 268435456 --iters 20 --warmup 3 \
        >"$OUT/pair-$src-$dst.json" 2>>"$LOG"
    rc=$?
    if [ $rc -ne 0 ]; then
        echo "{\"src\": $src, \"dst\": $dst, \"error\": \"probe_exit_$rc\"}" \
            >>"$OUT/pairs.jsonl"
    else
        tail -4 "$OUT/pair-$src-$dst.json" >>"$LOG"
        /home/sy/miniconda3/envs/fastllm6/bin/python -B -c "
import json,sys
rows=json.load(open('$OUT/pair-$src-$dst.json'))
print(json.dumps(rows[0], ensure_ascii=False))
" >>"$OUT/pairs.jsonl" 2>>"$LOG" || \
            echo "{\"src\": $src, \"dst\": $dst, \"error\": \"no_json\"}" \
            >>"$OUT/pairs.jsonl"
    fi
done

/home/sy/miniconda3/envs/fastllm6/bin/python -B - "$OUT" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
rows = []
for line in (out / "pairs.jsonl").read_text().splitlines():
    line = line.strip()
    if line:
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            pass

def same_group(a, b):
    return (a < 5) == (b < 5)

inside = [r for r in rows if r.get("memcpy_peer_gb_s") and
          same_group(r["src"], r["dst"])]
cross = [r for r in rows if r.get("memcpy_peer_gb_s") and
         not same_group(r["src"], r["dst"])]

def rng(items, key):
    vals = [i[key] for i in items if i.get(key)]
    return [round(min(vals), 2), round(max(vals), 2)] if vals else None

summary = {
    "pairs": rows,
    "intra_group_memcpy_gb_s": rng(inside, "memcpy_peer_gb_s"),
    "cross_group_memcpy_gb_s": rng(cross, "memcpy_peer_gb_s"),
    "intra_group_kernel_gb_s": rng(inside, "kernel_read_gb_s"),
    "cross_group_kernel_gb_s": rng(cross, "kernel_read_gb_s"),
    "reference_range_gb_s": [49.91, 51.93],
}
(out / "p2p-summary.json").write_text(
    json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
print(json.dumps(summary, ensure_ascii=False, indent=2))
PY

echo "EVIDENCE_DIR=$OUT"
