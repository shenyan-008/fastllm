#!/bin/bash
# 快速 P2P 复查脚本：几秒出结果，绝不跑全量。
#
# 用法:
#   ./p2p_quick_check.sh 0,1,2,3,4      # 测 GPU0-4 这一组（约 30 秒）
#   ./p2p_quick_check.sh 5,6,7,8,9      # 测 GPU5-9 这一组
#   ./p2p_quick_check.sh 0,1,2,3,4 <工具路径> 64 2   # 指定工具/缓冲/迭代
#
# 规则（用户 2026-10-02 指定）:
#   * 只测同一 PEX 组内部；跨 PEX 不属于验收项。
#   * 一个进程只暴露本组显卡，否则触发 peer mapping resources exhausted。
#   * 只查本次要测的卡：任一有计算进程 / 非零显存 / 非零利用率 => 退出等待。
#   * 缓冲不要小于 64MiB：小缓冲会低估并发聚合。
#
# 口径提醒（已实测）:
#   * 矩阵里的 SUM 是 N 个格子各自独占测的算术和，绝不能当聚合带宽。
#   * 正确的聚合口径 = 官方 one_to_all_read / all_to_one_read，本机实测 65.91 GB/s。
#   * 自己拼多进程的并发会低估（约 46-47），不作为验收口径。
set -u

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
GPUS="${1:-0,1,2,3,4}"
BIN="${2:-$SCRIPT_DIR/bin/nvbandwidth}"
BUF="${3:-64}"      # MiB，64 以下会低估并发聚合
ITERS="${4:-2}"
REF_LOW=49.91
REF_HIGH=51.93

IFS=',' read -ra want <<<"$GPUS"
is_wanted() {
    local idx="$1"
    for w in "${want[@]}"; do
        [ "$idx" = "$(echo "$w" | tr -d ' ')" ] && return 0
    done
    return 1
}

echo "=== [1/3] 空闲门禁（只查本次要测的卡）==="
busy=0
while IFS=',' read -r idx mem util; do
    idx=$(echo "$idx" | tr -d ' ')
    mem=$(echo "$mem" | tr -d ' ')
    util=$(echo "$util" | tr -d ' ')
    if is_wanted "$idx"; then
        echo "  GPU$idx 显存=${mem}MiB 利用率=${util}%"
        if [ "$mem" != "0" ] || [ "$util" != "0" ]; then
            busy=1
        fi
    fi
done < <(nvidia-smi --query-gpu=index,memory.used,utilization.gpu \
         --format=csv,noheader,nounits)

while IFS=',' read -r gpu_idx pid mem; do
    gpu_idx=$(echo "$gpu_idx" | tr -d ' ')
    pid=$(echo "$pid" | tr -d ' ')
    if [ -n "$pid" ] && is_wanted "$gpu_idx"; then
        echo "  计算进程: GPU$gpu_idx pid=$pid 显存=$(echo "$mem" | tr -d ' ')MiB"
        busy=1
    fi
done < <(nvidia-smi --query-compute-apps=gpu_index,pid,used_memory \
         --format=csv,noheader,nounits 2>/dev/null)

if [ "$busy" != "0" ]; then
    echo "结果: WAIT —— 本次要测的卡非空闲，按规则等待，不测。"
    exit 3
fi
echo "  结果: READY（本次要测的卡：无进程、0 显存、0 利用率）"

echo "=== [2/4] 单对上限（官方矩阵，逐对独占测量）==="
out=$(timeout 60 env CUDA_VISIBLE_DEVICES="$GPUS" "$BIN" \
      -t device_to_device_memcpy_read_ce -b "$BUF" -i "$ITERS" 2>&1)
echo "$out" | grep -E "^ *[0-9]|^SUM"

sum=$(echo "$out" | grep -oE '^SUM[^0-9]*[0-9.]+' | grep -oE '[0-9.]+$')
pairs=$(( ${#want[@]} * (${#want[@]} - 1) ))
if [ -z "$sum" ]; then
    echo "结果: FAIL —— 未取得带宽数据"
    exit 1
fi
per_pair=$(/home/sy/miniconda3/envs/fastllm6/bin/python -B -c "print(f'{$sum/$pairs:.2f}')")
echo "  SUM=$sum GB/s 是 $pairs 个格子各自独占测的算术和，不是并发吞吐。"
echo "  平均单对=$per_pair GB/s（PCIe3 x16 实测上限约 13.2）"

echo "=== [3/4] 并发聚合（相邻对同时跑，官方工具多进程）==="
UUID=$(nvidia-smi --query-gpu=index,uuid --format=csv,noheader,nounits | tr -d ' ')
mkdir -p "$SCRIPT_DIR/../../evidence/p2p-verify-20261002"
tmp=$(mktemp -d "$SCRIPT_DIR/../../evidence/p2p-verify-20261002/.conc-XXXXXX")
for ((i=0;i<${#want[@]}-1;i++)); do
    a=$(echo "${want[$i]}" | tr -d ' ')
    b=$(echo "${want[$((i+1))]}" | tr -d ' ')
    ua=$(echo "$UUID" | grep -E "^$a," | cut -d',' -f2)
    ub=$(echo "$UUID" | grep -E "^$b," | cut -d',' -f2)
    ( timeout 60 "$BIN" -t device_to_device_memcpy_read_ce --pair "$ua" "$ub" \
        -b "$BUF" -i "$ITERS" >"$tmp/$a-$b.txt" 2>&1 ) &
done
wait
conc=$(/home/sy/miniconda3/envs/fastllm6/bin/python -B -c "
import glob,re
tot=0.0
for f in sorted(glob.glob('$tmp/*.txt')):
    m=re.search(r'^SUM\s+\S+\s+([0-9.]+)', open(f).read(), re.M)
    if m: tot+=float(m.group(1))
print(f'{tot/2:.2f}')
")
rm -rf "$tmp"

echo "=== [4/5] 官方聚合口径：one_to_all_read（验收依据）==="
agg=$(timeout 90 env CUDA_VISIBLE_DEVICES="$GPUS" "$BIN" \
      -t one_to_all_read_ce -b 64 -i 3 2>&1 | grep -E '^SUM' | grep -oE '[0-9.]+$')
if [ -n "$agg" ]; then
    echo "  one_to_all_read_ce 聚合 = $agg GB/s（达标线 63）"
else
    echo "  one_to_all_read_ce 未取得数据"
fi

echo "=== [5/5] 判定 ==="
/home/sy/miniconda3/envs/fastllm6/bin/python -B -c "
per=$per_pair; conc=$conc
agg='$agg' or '0'
agg=float(agg)
print(f'  单对独占={per:.2f} GB/s')
print(f'  官方聚合(one_to_all_read)={agg:.2f} GB/s（达标线 63）')
print(f'  自拼多进程并发={conc:.2f} GB/s（仅参考，会低估，不作为验收口径）')
if per >= 12.0:
    print('  单对判定: PASS —— 达到 PCIe3 x16 实测量级')
else:
    print(f'  单对判定: 偏低({per:.2f} < 12)，需复查')
if agg >= 63.0:
    print('  聚合判定: PASS —— 达到 5 x 13.2 的设计上限')
else:
    print(f'  聚合判定: 偏低({agg:.2f} < 63)，需复查')
"
