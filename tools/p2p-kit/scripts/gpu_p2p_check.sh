#!/bin/bash
# 通用 P2P 快速测试（跨项目可移植）
#
# 用法:
#   gpu_p2p_check.sh [GPU列表] [二进制目录]
#   GPU列表  默认 0,1,2,3,4       例: 0,1,2,3  或  5,6,7,8,9
#   bin目录  默认本脚本同目录的 bin/
#
# 规则:
#   * 一组一个进程：同一进程里的显卡数不超过 8，否则驱动报
#     peer mapping resources exhausted（每卡最多映射 8 个对端）。
#   * 测前查占用：本次要测的卡有计算进程/非零显存/非零利用率就等待。
#   * 只跑快速项，不跑全量。
#   * 不产生任何临时文件；结果只打印到标准输出。
set -u

GPUS="${1:-0,1,2,3,4}"
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_DIR="${2:-$HERE/bin}"
NV="$BIN_DIR/nvbandwidth"
NCCL="$BIN_DIR/all_reduce_perf"

if [ ! -x "$NV" ]; then
    echo "缺少官方工具: $NV"
    echo "获取方式: git clone https://github.com/NVIDIA/nvbandwidth 后"
    echo "  cmake -DCMAKE_CUDA_ARCHITECTURES=<你的架构> <源码> && make"
    exit 2
fi

IFS=',' read -ra want <<<"$GPUS"
if [ "${#want[@]}" -gt 8 ]; then
    echo "错误: 一组最多 8 张卡（本组 ${#want[@]} 张），请拆成多组分别测。"
    exit 2
fi
is_wanted() { local i="$1" w; for w in "${want[@]}"; do [ "$i" = "$(echo "$w"|tr -d ' ')" ] && return 0; done; return 1; }

echo "===== 1. 空闲门禁（只查本次要测的卡）====="
busy=0
while IFS=',' read -r i m u; do
    i=$(echo "$i"|tr -d ' '); m=$(echo "$m"|tr -d ' '); u=$(echo "$u"|tr -d ' ')
    if is_wanted "$i"; then
        echo "  GPU$i 显存=${m}MiB 利用率=${u}%"
        { [ "$m" != "0" ] || [ "$u" != "0" ]; } && busy=1
    fi
done < <(nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader,nounits)
while IFS=',' read -r i p m; do
    i=$(echo "$i"|tr -d ' '); p=$(echo "$p"|tr -d ' ')
    if [ -n "$p" ] && is_wanted "$i"; then
        echo "  计算进程: GPU$i pid=$p"; busy=1
    fi
done < <(nvidia-smi --query-compute-apps=gpu_index,pid,used_memory --format=csv,noheader,nounits 2>/dev/null)
if [ "$busy" != "0" ]; then
    echo "结果: WAIT —— 本次要测的卡非空闲，等待，不测。"
    exit 3
fi
echo "  READY"

echo "===== 2. 单对上限（官方矩阵，逐对独占）====="
out=$(timeout 60 env CUDA_VISIBLE_DEVICES="$GPUS" "$NV" \
      -t device_to_device_memcpy_read_ce -b 64 -i 2 2>&1)
echo "$out" | grep -E "^ *[0-9]|^SUM"
sum=$(echo "$out" | grep -oE '^SUM[^0-9]*[0-9.]+' | grep -oE '[0-9.]+$')
n=$(( ${#want[@]} * (${#want[@]} - 1) ))
if [ -n "$sum" ]; then
    echo "  SUM=$sum 是 $n 个格子各自独占测的算术和，不是聚合带宽。"
fi

echo "===== 3. 聚合上限（官方 one_to_all_read，验收口径）====="
agg=$(timeout 90 env CUDA_VISIBLE_DEVICES="$GPUS" "$NV" \
      -t one_to_all_read_ce -b 64 -i 3 2>&1 | grep -E '^SUM' | grep -oE '[0-9.]+$')
echo "  one_to_all_read_ce = ${agg:-未取得} GB/s"

echo "===== 4. 直连延迟（纳秒；1-3 微秒为 PCIe 直连量级）====="
timeout 60 env CUDA_VISIBLE_DEVICES="$GPUS" "$NV" \
    -t device_to_device_latency_sm -b 1 -i 5 2>&1 | grep -E "^ *[0-9]" | head -6

if [ -x "$NCCL" ]; then
    echo "===== 5. 集合通信（官方 all_reduce_perf，校验必须 OK）====="
    timeout 90 env CUDA_VISIBLE_DEVICES="$GPUS" "$NCCL" \
        -b 8 -e 32M -f 4 -g "${#want[@]}" -n 10 -w 2 2>&1 | \
        grep -E "Avg bus bandwidth|Out of bounds|error|failure"
fi

echo "===== 判定参考 ====="
echo "  单对 12 GB/s 以上正常（PCIe3 x16 约 13.2，PCIe4 x16 约 25）"
echo "  聚合 one_to_all_read ≈ 单对 x 卡数（本机 5 卡 = 65.91）"
echo "  如果聚合明显低于 单对 x 卡数，说明并发路径有问题，需复查"
