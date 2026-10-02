#!/usr/bin/env bash
# 实机跑看门狗（2026-10-02 用户死命令落地）：
#   停机条件取"两者之一"，哪个先到都在**那一刻**停机，绝不允许继续占着 GPU 跑完剩余阶段：
#     ① 拿到关键数据：驱动日志出现 `compare rc=`（本轮全部判据已落盘）
#     ② 已注定失败：server.log 出现任何 `write_skipped`（判据①零丢点已不可能达标）
#   另加：驱动进程退出、或超过 --max-min 分钟 ⇒ 也停（防呆）。
#   停机动作：按**进程树**对自有 PID 发 SIGTERM（不使用 SIGKILL、不使用 pkill/pgrep -f），
#             等待退出，最后核对 `pgrep -x ftllm` 与 GPU5-9 显存，并写 STOP-REPORT。
#
# 用法： bash evidence/tools/stop_on_trigger.sh <run_dir> <driver_pid> <evidence_dir> [poll_s] [max_min]
# 说明：只对 <driver_pid> 的后代进程发信号 ⇒ 不会碰到其他项目的进程。
set -uo pipefail

RUN_DIR="${1:?run_dir 必填}"
DRIVER="${2:?driver_pid 必填}"
EVIDENCE="${3:?evidence_dir 必填}"
POLL="${4:-5}"
MAXMIN="${5:-60}"

START=$(date +%s)
log() { echo "[watchdog $(date +%H:%M:%S)] $*"; }

descendants() {   # 打印 root 及其全部后代 pid（先父后子）
  local all frontier next p line out="$1"
  all=$(ps -eo pid=,ppid= 2>/dev/null)
  frontier="$1"
  while [ -n "${frontier// /}" ]; do
    next=""
    for p in $frontier; do
      while read -r line; do
        [ -z "$line" ] && continue
        if [ "$(echo "$line" | awk '{print $2}')" = "$p" ]; then
          next="$next $(echo "$line" | awk '{print $1}')"
        fi
      done <<< "$all"
    done
    frontier="$next"
    out="$out $next"
  done
  echo $out
}

stop_tree() {     # $1 = 触发原因（人类可读）；$2 = 触发证据行
  local reason="$1" proof="$2"
  local pids kids
  pids=$(descendants "$DRIVER")
  log "触发停机：$reason"
  log "自有进程树：$pids"
  # 先子后父发 SIGTERM
  for p in $(echo "$pids" | tr ' ' '\n' | tac); do
    kill -TERM "$p" 2>/dev/null && log "SIGTERM $p"
  done
  for _ in $(seq 1 24); do
    kids=$(descendants "$DRIVER")
    alive=""
    for p in $kids; do ps -p "$p" >/dev/null 2>&1 && alive="$alive $p"; done
    [ -z "${alive// /}" ] && break
    sleep 5
  done
  sleep 2
  local still_ftllm still_gpu report
  still_ftllm=$(pgrep -x ftllm 2>/dev/null | tr '\n' ' ')
  still_gpu=$(nvidia-smi --query-gpu=index,memory.used --format=csv,noheader,nounits -i 5,6,7,8,9 2>/dev/null | tr '\n' ' ')
  report="$EVIDENCE/STOP-REPORT-$(date +%Y%m%d-%H%M%S).md"
  {
    echo "# 看门狗停机报告"
    echo
    echo "- 时间：$(date '+%F %T')"
    echo "- 触发原因：$reason"
    echo "- 触发证据：\`$proof\`"
    echo "- run-dir：\`$RUN_DIR\`"
    echo "- driver pid：$DRIVER；自有进程树：\`$pids\`"
    echo "- 停机方式：仅 SIGTERM（未用 SIGKILL/pkill）"
    echo "- 停机后仍存活的 ftllm：\`${still_ftllm:-无}\`"
    echo "- 停机后 GPU5-9（index,memory.used MiB）：\`$still_gpu\`"
    if [ -n "${still_ftllm// /}" ]; then
      echo "- ⚠️ 仍有 ftllm 存活：已如实记录，未强杀；请人工确认是否属自有进程。"
    fi
  } > "$report"
  log "已写停机报告：$report"
  log "ftllm 残留=[${still_ftllm:-无}] GPU=[$still_gpu]"
}

log "启动：run_dir=$RUN_DIR driver=$DRIVER poll=${POLL}s max=${MAXMIN}min"
while true; do
  now=$(date +%s)
  elapsed_min=$(( (now - START) / 60 ))

  if [ "$elapsed_min" -ge "$MAXMIN" ]; then
    stop_tree "超过看门狗上限 ${MAXMIN} 分钟（防呆）" "elapsed=${elapsed_min}min"
    exit 0
  fi

  if ! ps -p "$DRIVER" >/dev/null 2>&1; then
    # 驱动已退出：仍按"两触发之一"复查一次，然后结束守护
    log "驱动已退出，做最后一次触发复查"
    stop_tree "驱动进程已退出（收尾核查）" "driver $DRIVER gone"
    exit 0
  fi

  # ② 注定失败：任何 write_skipped ⇒ 判据①零丢点不可能达标
  server_logs=$(find "$RUN_DIR" -name server.log 2>/dev/null)
  for f in $server_logs; do
    if [ -f "$f" ] && grep -q "write_skipped" "$f" 2>/dev/null; then
      proof=$(grep -m1 "write_skipped" "$f" | cut -c1-200)
      stop_tree "已注定失败：出现 write_skipped（判据①不可能达标）" "$proof"
      exit 0
    fi
  done

  # ① 拿到关键数据：驱动日志出现 compare 结果
  if grep -q "compare rc=" "$EVIDENCE/one-session.log" 2>/dev/null; then
    proof=$(grep -m1 "compare rc=" "$EVIDENCE/one-session.log")
    stop_tree "已拿到关键数据：compare 结果已落盘" "$proof"
    exit 0
  fi

  sleep "$POLL"
done
