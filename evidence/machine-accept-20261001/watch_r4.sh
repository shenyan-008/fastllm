#!/bin/bash
# r4 持续监控：每 30 秒采样（进度/GPU/在途水位/命中/跳过），卡住或退出即结束并留下标记。
EV=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/evidence/machine-accept-20261001
R=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261001d/random-seg-r4
PID=$(cat $EV/random-seg-run4.pid)
W=$EV/random-seg-r4-watch.log
last_line=""; last_progress=$(date +%s)
for i in $(seq 1 400); do
  if ! ps -p $PID >/dev/null 2>&1; then echo "[$(date '+%T')] ■ r4 已退出（看门狗结束）" >> $W; break; fi
  line=$(tail -1 $EV/random-seg-run4.log 2>/dev/null)
  now=$(date +%s)
  if [ "$line" != "$last_line" ]; then last_line="$line"; last_progress=$now; fi
  idle=$((now-last_progress))
  gpu=$(nvidia-smi --query-gpu=memory.used,utilization.gpu --format=csv,noheader,nounits -i 5,6,7,8,9 2>/dev/null | tr '\n' ' ')
  files=$(ls $R/[abc]-*.json 2>/dev/null | wc -l)
  hitf=$(grep -l '"cached_tokens": [1-9]' $R/[abc]-*.json 2>/dev/null | wc -l)
  skips=$(grep -o 'reason=[a-z_0-9]*' $R/server.log 2>/dev/null | sort | uniq -c | tr '\n' ' ')
  wm=$(grep 'ssd-watermark:' $R/server.log 2>/dev/null | tail -1 | grep -o 'queued=[0-9]*.*store_inflight=[0-9]*' | cut -c1-90)
  echo "[$(date '+%T')] 静默=${idle}s 请求文件=${files} 有命中=${hitf} | GPU: $gpu| 跳过: $skips| $wm| 进度: $line" >> $W
  if [ $idle -gt 900 ]; then echo "[$(date '+%T')] ⚠⚠ 超过 900 秒无新进度，判定卡住，看门狗退出（不动进程，等指令）" >> $W; break; fi
  sleep 30
done
