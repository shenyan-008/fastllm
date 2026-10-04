#!/usr/bin/env bash
# 「唯一一次」实机验收驱动脚本（2026-10-02）
#
# 依据：evidence/machine-accept-20261001/ONE-RUN-CONTRACT.md（8 条硬门槛 / 8 个阶段 / 唯一停机触发点）
# 内容：① 主验收（随机分段真实流量，lane A→C→B 到 256,000，停服 native drain → 独立审计 → 重启测命中 → SELFCHECK）
#       ② 输出一致性对照（H=restore always 经预热+重启真命中；M=--prefix_cache false 完全不开缓存，逐字节 sha256）
# 停止：② 的 compare 打印结果之后立刻停机（脚本最后一步），不做任何"顺手再验"。
# 说明：M 选 --prefix_cache false（字面"不开缓存"）：它严格强于 "restore never"（若与完全不开缓存逐字节一致，
#       则"只不恢复"的情形自动成立），且起服次数相同、不额外耗电。
#
# 用法： bash evidence/tools/run_one_session.sh <tag> <run-dir> <log-dir>
#   例： bash evidence/tools/run_one_session.sh random-seg-r11 <abs>/random-seg-20261002h <abs>/evidence/machine-accept-20261001
set -uo pipefail

TAG="${1:?tag 必填}"
RUN_DIR="${2:?run-dir 必填（绝对路径）}"
LOG_DIR="${3:?log-dir 必填（绝对路径）}"

ROOT=/mnt/nvme/LLM/0925
REPO="$ROOT/fastllm-ssd-rewrite"
LIB="$REPO/build-rewrite/tools/ftllm/libfastllm_tools.so"
BASELINE="$REPO/build-rewrite/BASELINE-FROZEN.json"
PY=/home/sy/miniconda3/envs/fastllm5/bin/python
AB_DIR="$REPO/build-rewrite/ssd-throughput-v4/output-ab-$TAG"   # 按 run 唯一：避免复用旧目录被预检拒绝
AB_TAG=hitvsmiss

# D5（2026-10-04 用户批准）：默认值不得覆盖调用方 —— 调用方显式设了就尊重它（T1 压缩短跑要压额度）。
export FASTLLM_PREFIX_CACHE_SELFCHECK="${FASTLLM_PREFIX_CACHE_SELFCHECK:-1}"
# host 额度默认改为 0（=不设置 ⇒ 引擎按 EXPERIENCE.md:318 自动扩张 clamp(可用内存-4GiB, 2048MiB, 8192MiB)）。
# 旧值硬写 2048 会把额度钉死、让"扩张生效"的设计失效，直接关系到主#1 丢点是否重演。
export SSD_HOST_LIMIT_MB="${SSD_HOST_LIMIT_MB:-0}"

cd "$ROOT" || exit 64
echo "[one-session] 开始 $(date +%H:%M:%S) tag=$TAG run_dir=$RUN_DIR" | tee -a "$LOG_DIR/one-session.log"

# D5（2026-10-04 用户批准）：原先这些参数硬写在命令行 ⇒ T1 无法经同一入口压缩。现改为可被环境覆盖；
# 默认值＝T2 正式验收口径，保持不变。T1 用法见文件末尾注释。
FINAL_TOKENS="${ONE_SESSION_FINAL_TOKENS:-256000}"
INTERVAL="${ONE_SESSION_INTERVAL:-256}"
DISK_GB="${ONE_SESSION_DISK_GB:-128}"
TRAFFIC="${ONE_SESSION_TRAFFIC:-16}"
CONCURRENCY="${ONE_SESSION_CONCURRENCY:-3}"
# D5-a（2026-10-04 用户批准方案A）：口径**分层**。门③ 的唯一硬约束是 **interval=256**
# （驱动 测试/ssd_random_seg_acceptance.py:733 明写"仅 --interval 256 下判合同门③"；驱动内
# 并无 token 规模校验）。规模只决定"能否达到 99%/95%"的算术余地：interval=256 时尾差最大
# 255 token ⇒ 99% 需单请求 ≥25500 token（32K 档），95% 需 ≥5100（8K 档）。
# 故分三档，而不是"凡非 T2 口径一律不得判门③"（旧写法会把"interval=256 但规模小"也一刀切禁掉）：
#   T2                ：interval=256 且 4 个规模参数全等于正式口径 ⇒ 正式验收，不写标记
#   PRE-T2-PROBE      ：interval=256 但规模/参数不同 ⇒ 可给门③**早期读数**，**不替代** T2
#   GATE3-UNAVAILABLE ：interval≠256 ⇒ **不得判门③**（该口径下 0.99 结构性不可达）
IS_T2=1
[ "$FINAL_TOKENS" = 256000 ] && [ "$DISK_GB" = 128 ] \
  && [ "$TRAFFIC" = 16 ] && [ "$CONCURRENCY" = 3 ] || IS_T2=0
if [ "$INTERVAL" != 256 ]; then
  echo "[one-session] ⚠️ interval=$INTERVAL ≠ 256 ⇒ 本跑**不得判门③**（门③ 只在 interval=256 下判定）" | tee -a "$LOG_DIR/one-session.log"
  echo "GATE3-UNAVAILABLE reason=interval_neq_256 interval=$INTERVAL final_tokens=$FINAL_TOKENS" \
    > "$LOG_DIR/${TAG}-NOT-FOR-GATE3.marker"
elif [ "$IS_T2" = 0 ]; then
  echo "[one-session] ⚠️ 参数≠T2 正式口径：final-tokens=$FINAL_TOKENS interval=$INTERVAL disk-gb=$DISK_GB traffic=$TRAFFIC concurrency=$CONCURRENCY" | tee -a "$LOG_DIR/one-session.log"
  echo "[one-session] ℹ️ 本跑为 PRE-T2-PROBE：interval=256 ⇒ 可给门③**早期读数**（规模够时），但**不替代 T2 正式验收**" | tee -a "$LOG_DIR/one-session.log"
  echo "PRE-T2-PROBE interval=256 final_tokens=$FINAL_TOKENS disk_gb=$DISK_GB traffic=$TRAFFIC concurrency=$CONCURRENCY" \
    > "$LOG_DIR/${TAG}-PRE-T2-PROBE.marker"
fi

# ---------- 阶段 1：主验收 ----------
# 参数口径（2026-10-03 用户拍板）：interval 统一 256（与 AB 阶段一致，保证门④⑤可比）；
# --disk-gb 128（实测投影约 50 GB；128 留 ~2.5 倍余量，避免尾段触发配额淘汰——
# 淘汰会把最老存活检查点置 live=0，属脏状态）。
"$PY" -B "$ROOT/测试/ssd_random_seg_acceptance.py" \
  --tag "$TAG" --seed 20261001 --traffic "$TRAFFIC" --concurrency "$CONCURRENCY" \
  --interval "$INTERVAL" --final-tokens "$FINAL_TOKENS" --disk-gb "$DISK_GB" \
  --run-dir "$RUN_DIR" \
  --repo "$REPO" --library "$LIB" --baseline-manifest "$BASELINE" --matrix one-session \
  > "$LOG_DIR/${TAG}-main.log" 2>&1
MAIN_RC=$?
echo "[one-session] 主验收结束 rc=$MAIN_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 阶段 2：输出一致性（H → M(完全不开缓存) → compare）----------
# 修复：AB 阶段原先**未传 --interval**，取默认 2048，而主验收是 256 ⇒ 口径漂移、门④⑤不可比。
# 现统一传 256（用户 2026-10-03 拍板）。
"$PY" -B "$ROOT/测试/ssd_output_ab.py" --phase H --interval "$INTERVAL" \
  --run-dir "$AB_DIR" --tag "$AB_TAG" --library "$LIB" \
  > "$LOG_DIR/output-ab-H.log" 2>&1
H_RC=$?
echo "[one-session] AB-H rc=$H_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 阶段 2b（批0-b/P4-1 新增）：H 的自一致基线（复用 H 缓存再跑一次命中重放）----------
# 目的：区分"缓存导致输出分叉"与"引擎/批处理本身不可复现"。H1 != H2 ⇒ 门④的"逐字节"口径
# 从原理上不可判定，必须按合同 §8 第 4 条改走分数级等价。该阶段只多起一次服务。
"$PY" -B "$ROOT/测试/ssd_output_ab.py" --phase H2 --interval "$INTERVAL" \
  --run-dir "$AB_DIR" --tag "$AB_TAG" --library "$LIB" \
  > "$LOG_DIR/output-ab-H2.log" 2>&1
H2_RC=$?
echo "[one-session] AB-H2(自一致基线) rc=$H2_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

"$PY" -B "$ROOT/测试/ssd_output_ab.py" --phase M --m-prefix-cache-off --interval "$INTERVAL" \
  --run-dir "$AB_DIR" --tag "$AB_TAG" --library "$LIB" \
  > "$LOG_DIR/output-ab-M.log" 2>&1
M_RC=$?
echo "[one-session] AB-M(prefix_cache false) rc=$M_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 停机触发点：compare 打印后即结束 ----------
"$PY" -B "$ROOT/测试/ssd_output_ab.py" --compare \
  --run-dir "$AB_DIR" --tag "$AB_TAG" \
  > "$LOG_DIR/output-ab-compare.log" 2>&1
CMP_RC=$?

echo "[one-session] compare rc=$CMP_RC 主验收rc=$MAIN_RC H=$H_RC H2=$H2_RC M=$M_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 阶段 3（批0 新增）：门⑤ 按链恢复字节一致 —— T2 窗口外 CPU 补跑 ----------
# 依据：ONE-RUN-CONTRACT.md §8 第 3 条。原脚本不跑 routeb_probe ⇒ 门⑤ 结构性"未取得"
# （extract_verdict.py:86-88 只认 <run-dir>/*/routeb-probe.log）。该步骤**不需要 GPU**，
# 也不改变本脚本的退出码（仍以 compare 的 rc 为准）；失败只如实记为"未取得"。
PROBE_LOG="$RUN_DIR/${TAG}/routeb-probe.log"
if [ -x "$REPO/build-rewrite/routeb_probe" ]; then
  ( cd "$REPO/build-rewrite" && ./routeb_probe ) > "$PROBE_LOG" 2>&1
  PROBE_RC=$?
  echo "[one-session] routeb_probe(门⑤) rc=$PROBE_RC → $PROBE_LOG $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"
else
  echo "[one-session] routeb_probe 不存在：门⑤ 按'未取得'上报 $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"
fi

echo "[one-session] 停机触发点已到：请立即核对无 ftllm 进程 / 8081 空 / GPU5-9 显存清零" | tee -a "$LOG_DIR/one-session.log"
exit "$CMP_RC"

# ===========================================================================
# D5（2026-10-04）T1 压缩短跑用法 —— 不新增入口文件，纯环境变量（最小改动）：
#
#   FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=29 SSD_HOST_LIMIT_MB=600 \
#   ONE_SESSION_INTERVAL=2048 ONE_SESSION_FINAL_TOKENS=40000 \
#   ONE_SESSION_TRAFFIC=6 ONE_SESSION_CONCURRENCY=3 ONE_SESSION_DISK_GB=16 \
#   bash evidence/tools/run_one_session.sh <tag> <run-dir> <log-dir>
#
# 配方出处：EXPERIENCE.md:393（实测有区分力）。**两条已知假象必须避开**：
#   · pin 预算压到 2 MiB ⇒ interval=2048 的正常差量自己就 4 MiB ⇒ 假复现；
#   · host 压到 256 ⇒ 退化成 host_budget_no_victim 假洞。
# T1 产物由上面的 NOT-FOR-GATE3 标记 + 日志横幅声明，**不得用于判门③**；T1 可重复跑，不算"唯一一次"。
# ===========================================================================
