#!/usr/bin/env bash
# S3 故障注入（无需 root）：在"写入进行中"对服务 kill -9（掉电等价物），
# 然后①独立审计被强杀后的缓存目录（重放日志、逐对象校验 sha256、PREPARE/COMMIT 配对），
# ②报告尾部状态。预期：要么该检查点完整可用，要么被显式排除——绝不出现"半截可用"。
set -u
ROOT=/mnt/nvme/LLM/0925
RUN=$ROOT/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4
LIB=$ROOT/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so
TAG=s3-kill
cd "$ROOT"
env SSD_RUN="$RUN" SSD_LIB="$LIB" SSD_GPU_GROUP=1 SSD_PORT=8081 SSD_HASH_MODE=pool4 \
  /home/sy/miniconda3/envs/fastllm5/bin/python3 测试/ssd_write_acceptance.py \
  --tag "$TAG" --rounds 1 --storage-version 4 --sizes 16384 32768 --requests-per-size 1 &
RUNNER=$!
KILLED=0
for i in $(seq 1 3000); do
  PID=$(cat "$RUN/$TAG/round-1/server.pid" 2>/dev/null || true)
  if [ -n "${PID:-}" ] && kill -0 "$PID" 2>/dev/null; then
    if grep -q "commit-submitted" "$RUN/$TAG/round-1/server.log" 2>/dev/null; then
      sleep 0.4                       # 让强杀落在写盘窗口内
      kill -9 "$PID" 2>/dev/null && KILLED=$PID
      break
    fi
  fi
  sleep 0.2
done
echo "S3: killed_pid=${KILLED:-none} (runner=$RUNNER)"
wait $RUNNER 2>/dev/null
echo "S3: runner exit=$?  (预期非 0：服务被强杀)"
echo "S3: === 强杀后的缓存审计（独立重放）==="
/home/sy/miniconda3/envs/fastllm5/bin/python3 测试/ssd_audit_cache_v4.py "$RUN/$TAG/round-1/cache" 2>&1 | tail -4
echo "S3: 尾部状态计数（v4-store-cum 最后一次）"
grep -h "v4-store-cum" "$RUN/$TAG/round-1/server.log" 2>/dev/null | tail -1 | grep -o "rebuild_valid=[0-9]* rebuild_tail=[0-9]* rebuild_corrupt=[0-9]* rebuild_excluded=[0-9]*" || echo "(无 cum 行)"
