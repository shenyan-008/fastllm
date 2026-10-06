#!/bin/bash
# P2P 总复查：两组一次跑完，全部用绝对路径，输出只落项目内，禁止 /tmp。
#
# 用法（路径可省略，默认即绝对路径）:
#   /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_full_check.sh
#
# 只做测量，不改源码、不动别人的进程。任一所测显卡非空闲即等待。
set -u

ROOT=/mnt/nvme/LLM/0925/fastllm-tp5-pp2
QUICK=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/p2p_quick_check.sh
BIN=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/nvbandwidth
NCCL=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/all_reduce_perf
DIRECT=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/direct_vs_cpu_staged
OUT=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/evidence
STAMP=$(date -u +%Y%m%d-%H%M%S)
REPORT=$OUT/full-check-$STAMP.txt
WORK=$OUT/.work-$STAMP

mkdir -p "$OUT" "$WORK"

log() { echo "$@" | tee -a "$REPORT"; }

log "================================================================"
log "P2P 总复查  开始 $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "输出文件: $REPORT"
log "工作目录: $WORK"
log "================================================================"

# ---------- 1. 采集环境事实 ----------
log ""
log "--- 环境事实 ---"
nvidia-smi --query-gpu=index,name,pcie.link.gen.max,pcie.link.width.max \
    --format=csv,noheader | tee -a "$REPORT"
log "PCIe 拓扑（桥）:"
lspci -t 2>/dev/null | grep -E "02\.0|03\.0|09\.0|0a\.0" | head -6 | tee -a "$REPORT"

# ---------- 2. 两组快速 P2P ----------
status_all=0
for group in "0,1,2,3,4" "5,6,7,8,9"; do
    log ""
    log "################ 组 GPU $group ################"
    bash "$QUICK" "$group" "$BIN" 64 2 2>&1 | tee -a "$REPORT"
    rc=${PIPESTATUS[0]}
    if [ "$rc" != "0" ]; then
        log "组 $group 未通过或非空闲（脚本返回 $rc）"
        status_all=1
    fi
done

# ---------- 3. 直连 vs CPU 中转 对照 ----------
log ""
log "--- 直连 P2P vs 经 CPU 内存中转（GPU0<->GPU1）---"
CUDA_VISIBLE_DEVICES=0,1 "$DIRECT" 2>&1 | tee -a "$REPORT"

# ---------- 4. 集合通信（分组，必须） ----------
for g in 0 5; do
    log ""
    log "--- 官方 all_reduce_perf：组 GPU $g-$((g+4)) ---"
    timeout 90 env CUDA_VISIBLE_DEVICES=$g,$((g+1)),$((g+2)),$((g+3)),$((g+4)) \
        "$NCCL" -b 8 -e 32M -f 4 -g 5 -n 10 -w 2 2>&1 | \
        grep -E "Avg bus bandwidth|Out of bounds|Rank|error|failure" | tee -a "$REPORT"
done

# ---------- 5. 结论 ----------
log ""
log "================================================================"
log "结论判定"
log "  单对独占应 >= 12 GB/s；官方聚合 one_to_all_read_ce 应 >= 63 GB/s。"
log "  直连应明显高于经 CPU 中转（本机约 13.4 vs 6.4，约 2.1 倍）。"
log "  集合通信必须出现 Out of bounds values : 0 OK。"
log "================================================================"

# ---------- 6. /tmp 残留检查 ----------
log ""
log "--- /tmp 残留检查（本流程不应产生） ---"
leftover=$(ls -d /tmp/p2p* 2>/dev/null | wc -l)
log "  /tmp 下 p2p 相关残留数量: $leftover"
if [ "$leftover" != "0" ]; then
    log "  发现残留（可能是历史遗留，本流程不使用 /tmp）:"
    ls -d /tmp/p2p* 2>/dev/null | tee -a "$REPORT"
fi

rmdir "$WORK" 2>/dev/null
log ""
log "证据文件: $REPORT"
exit $status_all
