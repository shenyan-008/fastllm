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

export FASTLLM_PREFIX_CACHE_SELFCHECK=1
export SSD_HOST_LIMIT_MB=2048          # 用户拍板：验收负载回正（方案 §0.4）

cd "$ROOT" || exit 64
echo "[one-session] 开始 $(date +%H:%M:%S) tag=$TAG run_dir=$RUN_DIR" | tee -a "$LOG_DIR/one-session.log"

# ---------- 阶段 1：主验收 ----------
# 参数口径（2026-10-03 用户拍板）：interval 统一 256（与 AB 阶段一致，保证门④⑤可比）；
# --disk-gb 128（实测投影约 50 GB；128 留 ~2.5 倍余量，避免尾段触发配额淘汰——
# 淘汰会把最老存活检查点置 live=0，属脏状态）。
"$PY" -B "$ROOT/测试/ssd_random_seg_acceptance.py" \
  --tag "$TAG" --seed 20261001 --traffic 16 --concurrency 3 \
  --interval 256 --final-tokens 256000 --disk-gb 128 \
  --run-dir "$RUN_DIR" \
  --repo "$REPO" --library "$LIB" --baseline-manifest "$BASELINE" --matrix one-session \
  > "$LOG_DIR/${TAG}-main.log" 2>&1
MAIN_RC=$?
echo "[one-session] 主验收结束 rc=$MAIN_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 阶段 2：输出一致性（H → M(完全不开缓存) → compare）----------
# 修复：AB 阶段原先**未传 --interval**，取默认 2048，而主验收是 256 ⇒ 口径漂移、门④⑤不可比。
# 现统一传 256（用户 2026-10-03 拍板）。
"$PY" -B "$ROOT/测试/ssd_output_ab.py" --phase H --interval 256 \
  --run-dir "$AB_DIR" --tag "$AB_TAG" --library "$LIB" \
  > "$LOG_DIR/output-ab-H.log" 2>&1
H_RC=$?
echo "[one-session] AB-H rc=$H_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

"$PY" -B "$ROOT/测试/ssd_output_ab.py" --phase M --m-prefix-cache-off --interval 256 \
  --run-dir "$AB_DIR" --tag "$AB_TAG" --library "$LIB" \
  > "$LOG_DIR/output-ab-M.log" 2>&1
M_RC=$?
echo "[one-session] AB-M(prefix_cache false) rc=$M_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"

# ---------- 停机触发点：compare 打印后即结束 ----------
"$PY" -B "$ROOT/测试/ssd_output_ab.py" --compare \
  --run-dir "$AB_DIR" --tag "$AB_TAG" \
  > "$LOG_DIR/output-ab-compare.log" 2>&1
CMP_RC=$?

echo "[one-session] compare rc=$CMP_RC 主验收rc=$MAIN_RC H=$H_RC M=$M_RC $(date +%H:%M:%S)" | tee -a "$LOG_DIR/one-session.log"
echo "[one-session] 停机触发点已到：请立即核对无 ftllm 进程 / 8081 空 / GPU5-9 显存清零" | tee -a "$LOG_DIR/one-session.log"
exit "$CMP_RC"
