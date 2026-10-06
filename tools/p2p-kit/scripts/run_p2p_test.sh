#!/bin/bash
# ============================================================================
# GPU 间 P2P 快速测试（通用；可被任何项目、任何窗口调用）
#
# 用法:
#   bash /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_p2p_test.sh 0,1,2,3,4
#   bash /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_p2p_test.sh 5,6,7,8,9
#   bash .../run_p2p_test.sh --all          # 自动按拓扑分好组，逐组测（每组<=8张）
#
# 结果打印到屏幕，同时写入本包 results/<时间戳>/report.txt。
# 只读工具包：不在被调用项目里写任何东西；不碰别人的进程。
# ============================================================================
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT="$(dirname "$HERE")"
NV="$KIT/bin/nvbandwidth"
NCCL="$KIT/bin/all_reduce_perf"
DIRECT="$KIT/bin/direct_vs_cpu_staged"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
OUT="$KIT/results/$STAMP"
REPORT="$OUT/report.txt"
BUF="${P2P_BUF_MIB:-64}"
mkdir -p "$OUT"
log() { echo "$@" | tee -a "$REPORT"; }

usage() { sed -n '2,12p' "$0"; exit 2; }

# ---------------------------------------------------------------- 参数
if [ "$#" -lt 1 ]; then usage; fi
if [ "$1" = "--all" ]; then
    GROUPS=$(python3 - "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" <<'PY'
import re, subprocess, sys
n = int(sys.argv[1])
mat = {}
for l in subprocess.run(["nvidia-smi","topo","-m"],capture_output=True,text=True).stdout.splitlines():
    if re.match(r"^GPU\d+", l):
        p = l.split(); mat[int(p[0][3:])] = p[1:1+n]
par = list(range(n))
def f(x):
    while par[x]!=x: par[x]=par[par[x]]; x=par[x]
    return x
for i in range(n):
    for j,v in enumerate(mat.get(i,[])):
        if j<n and v in ("PIX","PEX"):
            a,b=f(i),f(j)
            if a!=b: par[b]=a
g={}
for i in range(n): g.setdefault(f(i),[]).append(i)
out=[]
for v in g.values():
    v=sorted(v)
    for k in range(0,len(v),8): out.append(",".join(map(str,v[k:k+8])))
print(";".join(out))
PY
)
else
    GROUPS="$1"
fi
log "================================================================"
log "GPU P2P 快速测试  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "分组: $GROUPS"
log "工具: $KIT/bin/（官方 nvbandwidth + 官方 nccl-tests）"
log "输出: $REPORT"
log "================================================================"
log ""
log "--- 环境 ---"
nvidia-smi --query-gpu=index,name,pcie.link.gen.max,pcie.link.width.max --format=csv,noheader | tee -a "$REPORT"

IFS=';' read -ra GARR <<<"$GROUPS"
OVERALL=0
for g in "${GARR[@]}"; do
    [ -z "$g" ] && continue
    IFS=',' read -ra want <<<"$g"
    log ""
    log "################ 组 GPU $g ################"

    # 门禁：只看本组
    busy=0
    for w in "${want[@]}"; do
        w=$(echo "$w" | tr -d ' ')
        line=$(nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader,nounits -i "$w" 2>/dev/null)
        mem=$(echo "$line" | cut -d, -f2 | tr -d ' ')
        util=$(echo "$line" | cut -d, -f3 | tr -d ' ')
        pids=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits -i "$w" 2>/dev/null | tr '\n' ' ' | tr -d ' ')
        log "  GPU$w 显存=${mem}MiB 利用率=${util}% 计算进程=${pids:-无}"
        { [ "${mem:-0}" != "0" ] || [ "${util:-0}" != "0" ] || [ -n "${pids:-}" ]; } && busy=1
    done
    if [ "$busy" != "0" ]; then
        log "  判定: WAIT —— 本组非空闲，跳过（不碰别人的进程）"
        OVERALL=1
        continue
    fi
    log "  门禁: READY"

    # 单对矩阵
    log "  [1/4] 单对独占带宽（官方 read_ce，${BUF}MiB）"
    mout=$(timeout 120 env CUDA_VISIBLE_DEVICES="$g" "$NV" -t device_to_device_memcpy_read_ce -b "$BUF" -i 2 2>&1)
    echo "$mout" | grep -E "^ *[0-9]|^SUM" | tee -a "$REPORT"
    sum=$(echo "$mout" | grep -oE '^SUM[^0-9]*[0-9.]+' | grep -oE '[0-9.]+$')
    n=${#want[@]}; pairs=$(( n*(n-1) ))
    per=$(python3 -c "print(f'{${sum:-0}/$pairs:.2f}')" 2>/dev/null); per=${per:-0}

    # 官方聚合
    log "  [2/4] 聚合带宽（官方 one_to_all_read_ce，验收口径）"
    agg=$(timeout 120 env CUDA_VISIBLE_DEVICES="$g" "$NV" -t one_to_all_read_ce -b "$BUF" -i 3 2>&1 | grep -E '^SUM' | grep -oE '[0-9.]+$')
    agg=${agg:-0}
    log "  one_to_all_read_ce = $agg GB/s（期望约 单对 x 卡数 = $(python3 -c "print(f'{$per*$n:.2f}')") GB/s）"

    # 延迟
    log "  [3/4] 延迟（官方 device_to_device_latency_sm，纳秒；1-3 微秒=PCIe 直连量级）"
    timeout 90 env CUDA_VISIBLE_DEVICES="$g" "$NV" -t device_to_device_latency_sm -b 1 -i 5 2>&1 | grep -E "^ *[0-9]" | tee -a "$REPORT"

    # 集合通信
    if [ -x "$NCCL" ]; then
        log "  [4/4] 集合通信（官方 all_reduce_perf；必须 Out of bounds values : 0 OK）"
        timeout 120 env CUDA_VISIBLE_DEVICES="$g" "$NCCL" -b 8 -e 32M -f 4 -g "$n" -n 10 -w 2 2>&1 | \
            grep -E "Avg bus bandwidth|Out of bounds|error|failure" | tee -a "$REPORT"
    fi

    # 判定
    verdict=$(P2P_PER="$per" P2P_AGG="$agg" P2P_N="$n" python3 -c "
import os
per=float(os.environ.get('P2P_PER') or 0)
agg=float(os.environ.get('P2P_AGG') or 0)
n=int(os.environ.get('P2P_N') or 1)
link_ok = per >= 10.0
agg_ok  = (agg >= per*n*0.90) if per>0 else False
print(f'  单对 {per:.2f} GB/s -> ' + ('PASS' if link_ok else '偏低'))
print(f'  聚合 {agg:.2f} GB/s / 期望 {per*n:.2f} -> ' + ('PASS' if agg_ok else '偏低'))
print('VERDICT=' + ('PASS' if (link_ok and agg_ok) else 'CHECK'))
")
    echo "$verdict" | tee -a "$REPORT"
    echo "$verdict" | grep -q "VERDICT=PASS" || OVERALL=1
done

# 直连 vs CPU 中转
if [ -x "$DIRECT" ]; then
    log ""
    log "################ 是否经过 CPU（直连 vs 主机内存中转）################"
    first=$(echo "${GARR[0]}" | cut -d, -f1,2)
    CUDA_VISIBLE_DEVICES="$first" "$DIRECT" 2>&1 | tee -a "$REPORT"
fi

log ""
log "================================================================"
log "判定基准: 单对≈该 PCIe 代数上限(Gen3x16≈13.2, Gen4x16≈25, Gen5x16≈50 GB/s)"
log "          聚合≈单对x卡数; 直连应显著高于经 CPU 中转; all_reduce 校验必须 OK"
log "证据: $REPORT"
log "总体: $([ "$OVERALL" = "0" ] && echo ALL_PASS || echo SOME_WAIT_OR_CHECK)"
exit 0
