#!/usr/bin/env bash
# 自动重跑监督器（2026-10-02 用户明确批准"自动重跑"）
# 起因：r14 被会话级清场连带杀掉，白等 8 小时无人发现。
# 规则（与用户纪律一致）：
#   · 每次尝试用**全新** tag 与 run-dir（绝不复用半成品 store ⇒ 不产生无效数据）
#   · 只有**非受控中止**才重跑：驱动退出 且 无 STOP-REPORT 且 one-session.log 无 `compare rc=`
#   · 受控停机（STOP-REPORT，通常因任何 write_skipped）或正常完成（compare rc= 落盘）⇒ 立即停止，不重跑
#   · 每次尝试都起"看门狗三触发"；驱动与看门狗均用 setsid 放入独立会话（免受会话清场影响）
#   · 开跑前等卡 5-9 全空（他人占用则等待；绝不 signal 他人进程）
#   · 两次尝试之间只对**本次尝试**的自有残留 PID 发 SIGTERM，并核对
# 用法： setsid bash evidence/tools/run_with_retry.sh <base-tag> <max-attempts> <run-dir-root> <log-root> [per-attempt-max-min]
set -uo pipefail

BASE_TAG="${1:?base-tag 必填}"
MAX="${2:-3}"
RUNDIR_ROOT="${3:?run-dir-root 必填}"
LOG_ROOT="${4:?log-root 必填}"
PER_ATTEMPT_MIN="${5:-150}"
REPO=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
SUP="$LOG_ROOT/retry-supervisor.log"
mkdir -p "$LOG_ROOT"
log() { echo "[supervisor $(date '+%F %T')] $*" >> "$SUP"; }

gpu_free() {
  local busy apps
  busy=$(nvidia-smi --query-gpu=index,memory.used --format=csv,noheader,nounits -i 5,6,7,8,9 | awk -F, '$2+0>0' | wc -l)
  apps=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader -i 5,6,7,8,9 2>/dev/null | wc -l)
  [ "$busy" = "0" ] && [ "$apps" = "0" ]
}
wait_gpu() {   # 最多等 ~3 小时
  local i
  for i in $(seq 1 180); do
    gpu_free && return 0
    log "等待 GPU5-9 空出（第 $i 次探测；只等不碰）"
    sleep 60
  done
  return 1
}

log "监督器启动 base=$BASE_TAG max=$MAX per_attempt_max=${PER_ATTEMPT_MIN}min pid=$$"
for a in $(seq 1 "$MAX"); do
  TAG="${BASE_TAG}-a${a}"
  RUNDIR="$RUNDIR_ROOT/$TAG"
  LOGDIR="$LOG_ROOT/one-session-$TAG"
  mkdir -p "$LOGDIR"
  log "第 $a/$MAX 次尝试开始 tag=$TAG run-dir=$RUNDIR log-dir=$LOGDIR"
  if ! wait_gpu; then log "GPU5-9 持续被占超过 3 小时 ⇒ 放弃（不碰他人进程）"; exit 21; fi

  setsid bash -c "echo \$\$ > '$LOGDIR/driver.pid'; exec bash '$REPO/evidence/tools/run_one_session.sh' '$TAG' '$RUNDIR' '$LOGDIR'" \
    > "$LOGDIR/driver.log" 2>&1 < /dev/null &
  sleep 5
  DP=$(cat "$LOGDIR/driver.pid" 2>/dev/null || true)
  if [ -z "${DP:-}" ]; then log "未取到驱动 PID ⇒ 中止"; exit 23; fi
  log "驱动 PID=$DP（独立会话）"

  setsid bash -c "echo \$\$ > '$LOGDIR/watchdog.pid'; exec bash '$REPO/evidence/tools/stop_on_trigger.sh' '$RUNDIR' '$DP' '$LOGDIR' 10 $PER_ATTEMPT_MIN 180" \
    > "$LOGDIR/watchdog.log" 2>&1 < /dev/null &
  sleep 8
  log "看门狗已起（max=${PER_ATTEMPT_MIN}min stall=180s）"

  # 等本此尝试的驱动退出（15s 粒度，预算 = 每次上限 + 10 分钟余量）
  LOOP=$(( PER_ATTEMPT_MIN * 4 + 40 ))
  for i in $(seq 1 "$LOOP"); do
    ps -p "$DP" >/dev/null 2>&1 || break
    sleep 15
  done
  sleep 20

  if ls "$LOGDIR"/STOP-REPORT-*.md >/dev/null 2>&1; then
    log "第 $a 次：**受控停机**（存在 STOP-REPORT）⇒ 不再重跑，留证据等人工判断"
    exit 0
  fi
  if grep -q 'compare rc=' "$LOGDIR/one-session.log" 2>/dev/null; then
    log "第 $a 次：**正常完成**（compare rc= 已落盘）⇒ 结束"
    exit 0
  fi

  log "第 $a 次：**非受控中止**（无 STOP-REPORT、无 compare）⇒ 准备自动重跑"
  # 只清理本次尝试的自有残留（命令行含本 tag），绝不碰他人
  for p in $(pgrep -f "$TAG" 2>/dev/null || true); do
    [ "$p" = "$$" ] && continue
    kill -TERM "$p" 2>/dev/null && log "SIGTERM 本次残留 $p"
  done
  for p in $(pgrep -x ftllm 2>/dev/null || true); do
    if tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "$TAG"; then
      kill -TERM "$p" 2>/dev/null && log "SIGTERM 本次自有 ftllm $p"
    fi
  done
  sleep 15
done
log "已达最大尝试次数 $MAX ⇒ 停止（最后一次的日志留作证据）"
exit 22
