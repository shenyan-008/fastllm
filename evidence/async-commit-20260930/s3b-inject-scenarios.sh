#!/usr/bin/env bash
# S3b：EIO / ENOSPC 注入（不用 root，LD_PRELOAD 只对 <cache>/v4/control.log 生效）
# 每个场景验四件事：①错误有没有被报出来 ②失败的检查点有没有被误发布
#                  ③重启后能不能正常读（runner 的 restart-hit） ④审计是否通过
set -u
ROOT=/mnt/nvme/LLM/0925
RUN=$ROOT/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4
LIB=$ROOT/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so
SHIM=$ROOT/fastllm-ssd-rewrite/evidence/async-commit-20260930/libinject-io.so
PY=/home/sy/miniconda3/envs/fastllm5/bin/python3
run() {   # fn errno skip count tag
  local fn=$1 errno=$2 skip=$3 count=$4 tag=$5
  echo "===== scenario $tag  (fn=$fn errno=$errno skip=$skip count=$count) ====="
  ( cd "$ROOT" && env LD_PRELOAD="$SHIM" INJECT_FN=$fn INJECT_ERRNO=$errno INJECT_SKIP=$skip \
      INJECT_COUNT=$count INJECT_PATH=control.log SSD_RUN="$RUN" SSD_LIB="$LIB" \
      SSD_GPU_GROUP=1 SSD_PORT=8081 SSD_HASH_MODE=pool4 \
      $PY 测试/ssd_write_acceptance.py --tag "$tag" --rounds 1 --storage-version 4 \
      --sizes 16384 32768 --requests-per-size 1 --restart-hit ) 2>&1 | tail -12
  echo "--- $tag 注入痕迹（插件自报）---"
  grep -h "\[inject\] FAIL" "$RUN/$tag/round-1/server.log" 2>/dev/null | head -3 || echo "(无)"
  echo "--- $tag 错误上报（产品自己的 write_skipped 原因）---"
  grep -h "write_skipped" "$RUN/$tag/round-1/server.log" 2>/dev/null | tail -2 || echo "(无 write_skipped)"
  echo "--- $tag 提交计数（committed vs enqueued）---"
  grep -h "v4-store-cum" "$RUN/$tag/round-1/server.log" 2>/dev/null | tail -1 | grep -o "live_checkpoints=[0-9]* live_bytes=[0-9]*" || echo "(无 cum 行)"
  echo "--- $tag 独立审计（重放＋逐对象摘要校验）---"
  $PY "$ROOT/测试/ssd_audit_cache_v4.py" "$RUN/$tag/round-1/cache" 2>&1 | tail -2
}
run write     28 2 1 inj-enospc-write
run fdatasync 5  2 1 inj-eio-sync
run write     5  2 3 inj-eio-write-x3
echo "ALL SCENARIOS DONE"
