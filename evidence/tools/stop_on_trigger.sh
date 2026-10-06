#!/usr/bin/env bash
# 实机跑看门狗（2026-10-02 用户死命令落地；同日按 r12 实测教训新增第三触发）：
#   停机条件取"三者之一"，哪个先到都在**那一刻**停机，绝不允许继续占着 GPU 跑完剩余阶段：
#     ① 拿到关键数据：驱动日志出现 `compare rc=`（本轮全部判据已落盘）
#     ② 已注定失败：server.log 出现任何 `write_skipped`（判据①零丢点（ONE-RUN-CONTRACT §1）已不可能达标）
#     ③ 零进展挂起（stall，r12 新增）：模型已就绪后，server.log 连续 N 秒零增长 + 进程仍存活 + GPU5-9 空闲
#        （r12 形态：server.log 30s 零增长、服务端 376% CPU 空转、GPU 利用率 0%、write_skipped=0
#         ⇒ ①② 都不响，看门狗没触发，白烧电。故补此触发。）
#   另加：驱动进程退出、或超过 --max-min 分钟 ⇒ 也停（防呆）。
#   停机动作：按**进程树**对自有 PID 发 SIGTERM（不使用 SIGKILL、不使用 pkill/pgrep -f），
#             等待退出，最后核对 `pgrep -x ftllm` 与 GPU5-9 显存，并写 STOP-REPORT。
#
# 用法： bash evidence/tools/stop_on_trigger.sh <run_dir> <driver_pid> <evidence_dir> [poll_s] [max_min] [stall_secs]
#   stall_secs（第三触发的 N）默认 180 秒；也可用环境变量 WATCHDOG_STALL_SECS 覆盖；0 = 关闭第三触发。
#   优先级：第 6 个参数 > 环境变量 WATCHDOG_STALL_SECS > 默认 180。
# 说明：只对 <driver_pid> 的后代进程发信号 ⇒ 不会碰到其他项目的进程。
set -uo pipefail

RUN_DIR="${1:?run_dir 必填}"
DRIVER="${2:?driver_pid 必填}"
EVIDENCE="${3:?evidence_dir 必填}"
POLL="${4:-5}"
MAXMIN="${5:-60}"
STALL_SECS="${6:-${WATCHDOG_STALL_SECS:-180}}"
case "$STALL_SECS" in ''|*[!0-9]*) STALL_SECS=180 ;; esac
GPU_IDX="${WATCHDOG_GPU_INDEX:-5,6,7,8,9}"
CLK_TCK=$(getconf CLK_TCK 2>/dev/null || echo 100)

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

# ---------- ③ 零进展挂起（stall）辅助函数 ----------
# 判据：模型已就绪 + 服务进程仍存活 + 被监控 server.log 连续 STALL_SECS 秒零增长 + GPU5-9 空闲。
# 误判防护（四道闸，均在注释与 STOP-REPORT 里写明）：
#   ① 加载期：驱动日志尚无 `服务就绪`（且 server.log 尚无 `Warmup`）⇒ 跳过。
#      理由：加载/预热阶段 GPU 与日志都可能短暂静止，此时"零增长 + GPU 空闲"不是挂起。
#   ② 停服/审计期：驱动日志里最后一个阶段标记是 `停服`/`审计` ⇒ 跳过。
#      理由：native drain 与独立审计阶段 GPU 本就空闲、server.log 本就不增长（审计读盘），属正常。
#   ③ 重启空窗/收尾：`服务就绪 pid=N` 的 N 已不存在 ⇒ 跳过。
#      理由：主验收脚本收尾会 stop_server（无日志行），之后的输出一致性 AB 阶段主 server.log 必然静止；
#            用"服务进程存活"这一条把这段静止与真挂起区分开。
#   ④ 正常长生成：只要日志仍在增长，或 GPU 利用率非 0，就不触发。
#      理由：r9 实测最慢单请求 156s（< 默认 N=180s）且生成时 GPU 忙；"长生成"与"挂起"靠
#            "GPU 是否真在干活"区分，而非靠请求时长。
# 自测开关（生产不设置）：WATCHDOG_GPU_IDLE_OVERRIDE=1/0 强制"GPU 空闲"结论，使无 GPU 自测可复现；
#   不设置时一律实查 nvidia-smi（查询只读，不占用/不改变 GPU）。

newest_main_log() {   # 当前轮驱动进度日志：evidence 目录下 mtime 最新的 *-main.log 或 main.log
  # RCA 3（2026-10-03，真机 merge-verify-a1 实证）：旧实现只匹配 `*-main.log`，而本轮驱动日志
  # 实际叫 `main.log` ⇒ mlog 为空 ⇒ `in_gap_phase()` 直接 return 1、`ready_pid_from_log()` 取不到
  # pid ⇒ 防护②（停服/审计窗口不判 stall）与防护③（换 pid 重置计时）**同时失效**。
  local f
  f=$(ls -1t "$EVIDENCE"/*-main.log "$EVIDENCE"/main.log 2>/dev/null | head -1)
  [ -n "$f" ] && printf '%s\n' "$f"
  return 0
}

newest_server_log() { # run-dir 下 mtime 最新的 server 日志
  # RCA 3：旧实现只匹配 `server.log`，**看不到重启阶段的 `server-restart.log`** ⇒ 首服日志冻结后
  # 计时器永不重置、误判"零进展"并杀掉驱动。这里放宽为 `server*.log`（仍按 mtime 取最新）。
  local f
  f=$(find "$RUN_DIR" -name 'server*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)
  [ -n "$f" ] && printf '%s\n' "$f"
  return 0
}

ready_pid_from_log() { # 驱动日志里最后一次 `服务就绪 pid=N` 的 N
  local log="${1:-}"
  [ -n "$log" ] && [ -f "$log" ] || return 0
  grep -oE '服务就绪 pid=[0-9]+' "$log" 2>/dev/null | tail -1 | grep -oE '[0-9]+'
  return 0
}

in_gap_phase() {      # 0 = 处于停服/审计窗口（禁用 stall）；1 = 在服务窗口
  local log="${1:-}" last
  [ -n "$log" ] && [ -f "$log" ] || return 1
  last=$(grep -nE '服务就绪|停服|审计' "$log" 2>/dev/null | tail -1)
  [ -n "$last" ] || return 1
  case "$last" in *服务就绪*) return 1 ;; *) return 0 ;; esac
}

gpu_util_rows() { # 自测 override 生效时不查 GPU，返回占位行（保证自测不碰 GPU）
  if [ -n "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" ]; then printf 'index,utilization.gpu [override=%s]\n' "$WATCHDOG_GPU_IDLE_OVERRIDE"; return 0; fi
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  nvidia-smi --query-gpu=index,utilization.gpu --format=csv,noheader,nounits -i "$GPU_IDX" 2>/dev/null; }
gpu_mem_rows()  { # 自测 override 生效时不查 GPU，返回占位行
  if [ -n "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" ]; then printf 'index,memory.used [override=%s]\n' "$WATCHDOG_GPU_IDLE_OVERRIDE"; return 0; fi
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  nvidia-smi --query-gpu=index,memory.used     --format=csv,noheader,nounits -i "$GPU_IDX" 2>/dev/null; }

gpu_all_idle() {      # 0 = 确认 5 卡利用率全为 0；非 0 = 忙/未知（一律按"不空闲"处理，宁可不触发也不误停）
  [ "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" = "1" ] && return 0
  [ "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" = "0" ] && return 1
  local rows u i
  for i in 1 2 3; do
    rows=$(gpu_util_rows)
    [ -n "$rows" ] || return 1
    while IFS=',' read -r _idx u; do
      u=$(printf '%s' "$u" | tr -d ' \r')
      case "$u" in ''|*[!0-9]*) return 1 ;; esac
      [ "$u" -eq 0 ] || return 1
    done <<< "$rows"
    [ "$i" -lt 3 ] && sleep 1
  done
  return 0
}

proc_jiffies() {      # 进程累计 CPU（utime+stime，jiffies）；读不到输出空串
  local pid="${1:-}" s
  [ -n "$pid" ] && [ -r "/proc/$pid/stat" ] || return 0
  s=$(cat "/proc/$pid/stat" 2>/dev/null) || return 0
  s=${s##*\)}
  set -- $s
  printf '%s' "$(( ${12:-0} + ${13:-0} ))"
  return 0
}

tree_jiffies() {      # driver 进程树累计 CPU（jiffies）
  local p sum=0 j
  for p in $(descendants "$DRIVER"); do
    j=$(proc_jiffies "$p"); [ -n "$j" ] && sum=$(( sum + j ))
  done
  printf '%s' "$sum"
}

cpu_pct() {           # $1=起始 jiffies $2=结束 jiffies $3=秒数 ⇒ 区间平均 CPU%
  local j0="${1:-}" j1="${2:-}" secs="${3:-0}"
  case "${j0}${j1}" in ''|*[!0-9]*) printf 'n/a'; return 0 ;; esac
  [ "$secs" -gt 0 ] || { printf 'n/a'; return 0; }
  awk -v a="$j0" -v b="$j1" -v c="$CLK_TCK" -v s="$secs" 'BEGIN{printf "%.0f", (b-a)/c/s*100}'
  return 0
}

stall_reset() {       # 清空零进展计时状态
  STALL_FILE=""; STALL_PID=""; STALL_BYTES=""; STALL_START=""; STALL_LASTGROW=""
  STALL_J0=""; STALL_DJ0=""; STALL_MEM0=""; STALL_SKIP=""
}

stall_mem0() {        # 记录窗口起点显存（自测 override 时不查 GPU）
  if [ -n "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" ]; then printf '(override=%s)' "$WATCHDOG_GPU_IDLE_OVERRIDE"; else gpu_mem_rows; fi
}

stop_tree() {     # $1 = 触发原因（人类可读）；$2 = 触发证据行；$3 = 追加证据（可空）
  local reason="$1" proof="$2" extra="${3:-}"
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
    if [ -n "$extra" ]; then
      echo
      echo "## 触发证据明细"
      printf '%s\n' "$extra"
    fi
    if [ -n "${still_ftllm// /}" ]; then
      echo "- ⚠️ 仍有 ftllm 存活：已如实记录，未强杀；请人工确认是否属自有进程。"
    fi
  } > "$report"
  log "已写停机报告：$report"
  log "ftllm 残留=[${still_ftllm:-无}] GPU=[$still_gpu]"
}

stall_reset
STALL_LASTSKIP=""
log "启动：run_dir=$RUN_DIR driver=$DRIVER poll=${POLL}s max=${MAXMIN}min stall=${STALL_SECS}s gpu=$GPU_IDX"
while true; do
  now=$(date +%s)
  elapsed_min=$(( (now - START) / 60 ))

  if [ "$elapsed_min" -ge "$MAXMIN" ]; then
    stop_tree "超过看门狗上限 ${MAXMIN} 分钟（防呆）" "elapsed=${elapsed_min}min"
    exit 0
  fi

  if ! ps -p "$DRIVER" >/dev/null 2>&1; then
    # 驱动已退出：仍按"触发之一"复查一次，然后结束守护
    log "驱动已退出，做最后一次触发复查"
    stop_tree "驱动进程已退出（收尾核查）" "driver $DRIVER gone"
    exit 0
  fi

  # ② 注定失败：任何 write_skipped ⇒ 判据①零丢点（ONE-RUN-CONTRACT §1）不可能达标
  # RCA 3：扫描范围同样放宽为 server*.log（旧实现漏掉重启阶段的 server-restart.log）。
  server_logs=$(find "$RUN_DIR" -name 'server*.log' 2>/dev/null)
  for f in $server_logs; do
    if [ -f "$f" ] && grep -q "write_skipped" "$f" 2>/dev/null; then
      proof=$(grep -m1 "write_skipped" "$f" | cut -c1-200)
      stop_tree "已注定失败：出现 write_skipped（判据①零丢点（ONE-RUN-CONTRACT §1）不可能达标）" "$proof"
      exit 0
    fi
  done

  # ① 拿到关键数据：驱动日志出现 compare 结果
  if grep -q "compare rc=" "$EVIDENCE/one-session.log" 2>/dev/null; then
    proof=$(grep -m1 "compare rc=" "$EVIDENCE/one-session.log")
    stop_tree "已拿到关键数据：compare 结果已落盘" "$proof"
    exit 0
  fi

  # ③ 零进展挂起：模型已就绪 + 服务进程存活 + server.log 连续零增长 + GPU5-9 空闲 ⇒ 判定挂起
  if [ "$STALL_SECS" -gt 0 ]; then
    mlog=$(newest_main_log)
    slog=$(newest_server_log)
    spid=$(ready_pid_from_log "$mlog")
    ready=""
    if [ -n "$mlog" ] && grep -q '服务就绪' "$mlog" 2>/dev/null; then
      ready=1
    elif [ -n "$slog" ] && grep -q 'Warmup' "$slog" 2>/dev/null; then
      # 驱动日志尚未出现时的兜底就绪代理：比"server.log 存在"更严，避开权重加载期
      ready=1; spid=""
    fi
    if [ -z "$ready" ]; then
      stall_reset; STALL_SKIP="加载期（尚无 服务就绪/Warmup）"
    elif in_gap_phase "$mlog"; then
      stall_reset; STALL_SKIP="停服/审计期（GPU 空闲属正常）"
    elif [ -n "$spid" ] && ! ps -p "$spid" >/dev/null 2>&1; then
      stall_reset; STALL_SKIP="服务进程已退出（重启空窗/收尾）"
    elif [ -z "$slog" ]; then
      stall_reset; STALL_SKIP="尚无 server.log"
    else
      sz=$(stat -c %s "$slog" 2>/dev/null)
      if [ "$slog" != "$STALL_FILE" ] || [ "$spid" != "$STALL_PID" ]; then
        # 换了被监控文件/服务进程（重启）⇒ 重新计时
        STALL_FILE="$slog"; STALL_PID="$spid"; STALL_BYTES="$sz"
        STALL_START="$now"; STALL_LASTGROW="$now"
        STALL_J0=$(proc_jiffies "${spid:-$DRIVER}"); STALL_DJ0=$(tree_jiffies); STALL_MEM0=$(stall_mem0)
      elif [ "$sz" != "$STALL_BYTES" ]; then
        # 日志有增长 ⇒ 刷新"最后增长时间"并重新计时
        STALL_BYTES="$sz"; STALL_START="$now"; STALL_LASTGROW="$now"
        STALL_J0=$(proc_jiffies "${spid:-$DRIVER}"); STALL_DJ0=$(tree_jiffies); STALL_MEM0=$(stall_mem0)
      elif [ -z "$STALL_START" ]; then
        STALL_START="$now"
      fi
      STALL_SKIP="监控中"
      stall_elapsed=$(( now - STALL_START ))
      if [ "$stall_elapsed" -ge "$STALL_SECS" ]; then
        rows=$(gpu_util_rows); mem_now=$(gpu_mem_rows)
        gpu_ok=""; gpu_note=""
        if [ "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" = "1" ]; then
          gpu_ok=1; gpu_note="自测 override=1 强制判定 GPU 空闲（未实查）"
        elif [ "${WATCHDOG_GPU_IDLE_OVERRIDE:-}" = "0" ]; then
          gpu_ok=""; gpu_note="自测 override=0 强制判定 GPU 非空闲（未实查）"
        elif gpu_all_idle; then
          gpu_ok=1; gpu_note="利用率全 0（3 次采样、间隔 1s）"
        elif [ -z "$rows" ] && [ -n "$mem_now" ] && [ "$mem_now" = "$STALL_MEM0" ]; then
          gpu_ok=1; gpu_note="利用率不可读，但显存与窗口起点逐项相同"
        fi
        if [ -n "$gpu_ok" ]; then
          lastgrow=$(date '+%F %T' -d "@$STALL_LASTGROW" 2>/dev/null || echo "$STALL_LASTGROW")
          cpu_now=$(proc_jiffies "${spid:-$DRIVER}"); tree_now=$(tree_jiffies)
          cpu_inst=$(cpu_pct "$STALL_J0" "$cpu_now" "$stall_elapsed")
          tree_inst=$(cpu_pct "$STALL_DJ0" "$tree_now" "$stall_elapsed")
          ps_cpu=$(ps -o %cpu= -p "${spid:-$DRIVER}" 2>/dev/null | tr -d ' ')
          extra=$(printf -- '- 零进展判据：server.log `%s` 连续 **%s 秒**零增长（阈值 N=%s 秒），当前 %s 字节\n- server.log 最后一次增长：%s\n- 服务进程 pid=%s：本窗口平均 CPU=%s%%（ps 生命周期均值 %s%%）\n- driver(%s) 进程树：本窗口平均 CPU=%s%%\n- GPU%s 利用率采样（3 次）：\n```\n%s\n```\n- 显存采样：%s\n- GPU 空闲判据：%s\n- 误判防护：已排除 ①加载期 ②停服/审计期 ③服务进程已退出（重启空窗/收尾）；详见本文件注释与 ONE-RUN-CONTRACT.md §3' \
            "$slog" "$stall_elapsed" "$STALL_SECS" "$sz" "$lastgrow" \
            "${spid:-无（用 driver 代查）}" "$cpu_inst" "${ps_cpu:-n/a}" "$DRIVER" "$tree_inst" \
            "$GPU_IDX" "${rows:-（无输出）}" "${mem_now:-（无输出）}" "$gpu_note")
          stop_tree "零进展挂起（stall）：server.log 连续 ${stall_elapsed}s 零增长 + 服务进程存活 + GPU${GPU_IDX} 空闲" \
                    "stall: ${slog} bytes=${sz} unchanged=${stall_elapsed}s last_grow=${lastgrow}" "$extra"
          exit 0
        fi
      fi
    fi
    if [ "$STALL_SKIP" != "${STALL_LASTSKIP:-}" ]; then
      log "③零进展挂起状态：$STALL_SKIP"
      STALL_LASTSKIP="$STALL_SKIP"
    fi
  fi

  sleep "$POLL"
done
