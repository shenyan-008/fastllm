#!/usr/bin/env bash
# P1「短写 / 半截记录（torn record）」故障注入场景 —— 可重放脚本。
#
# 目标：实测产品修复①（src/utils/disk_prefix_format_v4.cpp:737-752，AppendRecordToFile 的
# "写入一旦开始，任何失败路径都必须 ftruncate 截回写前长度"）在真实短写/半截记录下的行为。
#
# 做法：用本目录新增的 shortwrite-inject.c（LD_PRELOAD，只读注入，不改产品源码）：
#   · 真实短写       ：只把前 K 字节写进 <cache>/v4/control.log 并返回 K（POSIX 合法短写）
#   · 短写后报错     ：写进 K 字节后返回 -1 + EIO（盘上留下半截记录 = torn record）
#   · 短写后重试失败 ：第 1 次返回 K，第 2 次（调用方重试剩余字节）返回 -1 + EIO
#   · 回滚也失败     ：再让 ftruncate 失败（反证：证明半截字节真的在盘上、回滚是唯一防线）
# 然后用**独立进程**重开存储核对：
#   ① 注入确实命中（[inject-sw] HIT 行含路径/次数/字节数/fstat 前后大小）；
#   ② 半截记录之后：目标检查点必须读不到、已提交检查点不连坐、RebuildIndex 必须成功
#      （不得因序号复用/尾部残缺被判 v4_control_sequence / CorruptControl）；
#   ③ 不注入的对照组逐字节一致、rebuild ok。
#
# 硬约束：所有临时夹具、日志都在本目录内；不写 /tmp（TMPDIR 指向项目内 scratch）；
#         不改产品源码/测试/CMakeLists；不覆盖任何既有证据（输出都在 logs-torn/ 与 scratch-torn/）。
#
# 用法：
#   bash shortwrite-scenarios.sh
#   RUN_ID=torn-run-1 bash shortwrite-scenarios.sh      # 指定运行目录（已存在则自动加时间后缀，不覆盖）
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
SHIM_SRC=$HERE/shortwrite-inject.c
SHIM=$HERE/libinject-shortwrite.so
FIX_SRC=$HERE/p1-store-failpoint-fixture.cpp
FIX=$HERE/shortwrite-fixture
DUMP=$HERE/p1-dump-control-log.py
DBCHECK=$HERE/shortwrite-dbcheck.py
OBJDIR=$REPO/build-rewrite/CMakeFiles/disk_prefix_store_test.dir

RUN_ID=${RUN_ID:-$(date +%Y%m%d-%H%M%S)}
SCRATCH=$HERE/scratch-torn/$RUN_ID
LOGS=$HERE/logs-torn/$RUN_ID
if [ -e "$LOGS" ] || [ -e "$SCRATCH" ]; then
    RUN_ID="$RUN_ID-$(date +%H%M%S)"
    SCRATCH=$HERE/scratch-torn/$RUN_ID
    LOGS=$HERE/logs-torn/$RUN_ID
fi
mkdir -p "$SCRATCH" "$LOGS"
export TMPDIR="$SCRATCH/buildtmp"   # 禁止写 /tmp：编译临时产物也必须在项目内
mkdir -p "$TMPDIR"
SUMMARY=$LOGS/summary.txt
: >"$SUMMARY"

CHECKS=0
FAILS=0
FINDINGS=0
TARGET_KEY=$(printf 'p1-target' | sha256sum | cut -d' ' -f1)

say() { echo "$*" | tee -a "$SUMMARY"; }

build_busy() { ps -eo comm= | grep -qxE 'make|cc1plus|nvcc|ciccu|cicc|cmake'; }
wait_build_idle() {
    local n=0
    while build_busy; do
        n=$((n + 1))
        if [ $n -gt 180 ]; then
            say "  [wait] build-rewrite 仍在编译（>15min），放弃以免链接到不一致的 .o"
            exit 3
        fi
        [ $n -eq 1 ] && say "  [wait] 检测到 build-rewrite 正在编译，等待其结束（同一 build 目录只允许一个 make）..."
        sleep 5
    done
}

# ---- 0. 编译注入器 + 链接夹具（只用已编译好的存储目标文件，不动 CMakeLists）----
build_all() {
    say "== 编译注入器 shortwrite-inject.c =="
    gcc -shared -fPIC -O2 -Wall -o "$SHIM" "$SHIM_SRC" -ldl >"$LOGS/build-shim.log" 2>&1
    local rc=$?
    say "   shim rc=$rc sha256=$(sha256sum "$SHIM" 2>/dev/null | cut -c1-16)"
    [ $rc -eq 0 ] || { say "  注入器编译失败，见 $LOGS/build-shim.log"; exit 2; }

    wait_build_idle
    say "== 链接夹具 shortwrite-fixture（源码复用现成 p1-store-failpoint-fixture.cpp）=="
    /usr/bin/c++ -DFASTLLM_DISK_PREFIX_CACHE -DFASTLLM_DISK_PREFIX_CACHE_TESTING=1 \
        -I"$REPO/include" -I"$REPO/include/utils" -I"$REPO/third_party/json11" \
        --std=c++17 -O2 -pthread -o "$FIX" "$FIX_SRC" \
        "$OBJDIR/src/utils/disk_prefix_cache.cpp.o" \
        "$OBJDIR/src/utils/disk_prefix_format_v4.cpp.o" \
        "$OBJDIR/src/utils/disk_prefix_legacy_v3_reader.cpp.o" \
        "$OBJDIR/src/utils/disk_prefix_storage_config.cpp.o" \
        "$OBJDIR/src/utils/disk_prefix_write_coordinator.cpp.o" \
        "$OBJDIR/third_party/json11/json11.cpp.o" \
        -Wl,-rpath,/home/sy/miniconda3/lib -lcrypto /home/sy/miniconda3/lib/libsqlite3.so -pthread \
        >"$LOGS/build-fixture.log" 2>&1
    rc=$?
    say "   fixture rc=$rc sha256=$(sha256sum "$FIX" 2>/dev/null | cut -c1-16)"
    [ $rc -eq 0 ] || { say "  夹具链接失败，见 $LOGS/build-fixture.log"; exit 2; }
    say "   被验证的产品目标文件（build-rewrite/disk_prefix_store_test.dir，可能与工作区源码不同步）："
    sha256sum "$OBJDIR/src/utils/disk_prefix_cache.cpp.o" \
              "$OBJDIR/src/utils/disk_prefix_format_v4.cpp.o" 2>/dev/null | sed 's/^/     /' | tee -a "$SUMMARY"
}

PHASE() { local log=$1; shift; "$FIX" "$@" >>"$log" 2>&1; echo "rc=$?" >>"$log"; }

# inj_write <log> <skip> <count> <short|then|retry> <bytes> [--no-rollback] <phase> [args...]
inj_write() {
    local log=$1 skip=$2 count=$3 mode=$4 bytes=$5
    shift 5
    local envs=(SHORT_BYTES="$bytes")
    case "$mode" in
        then) envs+=(SHORT_THEN_ERR=1) ;;
        retry) envs+=(SHORT_RETRY_ERR=1) ;;
        short) ;;
        *) echo "bad mode $mode" >&2; exit 64 ;;
    esac
    if [ "${1:-}" = "--no-rollback" ]; then envs+=(SHORT_NO_ROLLBACK=1); shift; fi
    env LD_PRELOAD="$SHIM" INJECT_PATH=control.log INJECT_SKIP="$skip" INJECT_COUNT="$count" \
        "${envs[@]}" "$FIX" "$@" >>"$log" 2>&1
    echo "rc=$?" >>"$log"
}

CHK() {
    local log=$1 desc=$2 pat=$3 want=${4:-present} got
    if grep -qE "$pat" "$log"; then got=present; else got=absent; fi
    CHECKS=$((CHECKS + 1))
    if [ "$got" = "$want" ]; then
        say "  [judge] PASS  $desc"
    else
        say "  [judge] FAIL  $desc  (want=$want got=$got pat='$pat')"
        FAILS=$((FAILS + 1))
    fi
}

# FIND：断言"产品侧问题复现了"（复现=计入 FINDINGS；没复现=脚本判据失效，计入 FAILS）
FIND() {
    local log=$1 desc=$2 pat=$3
    CHECKS=$((CHECKS + 1))
    if grep -qE "$pat" "$log"; then
        say "  [finding] 复现产品侧问题：$desc"
        FINDINGS=$((FINDINGS + 1))
    else
        say "  [judge] FAIL  期望复现的问题未出现：$desc  (pat='$pat')"
        FAILS=$((FAILS + 1))
    fi
}

newcase() { local d=$SCRATCH/$1; mkdir -p "$d"; echo "$d"; }
logfile() { echo "$LOGS/$1.log"; }
size_of() { stat -c '%s' "$1"; }

CHK_SIZE() { # <desc> <got> <want>
    CHECKS=$((CHECKS + 1))
    if [ "$2" = "$3" ]; then
        say "  [judge] PASS  $1 (=$2)"
    else
        say "  [judge] FAIL  $1 (got=$2 want=$3)"
        FAILS=$((FAILS + 1))
    fi
}

check_dump() { # <log> <tag> <caseDir> <expect_records> <no|yes trailing>
    local L=$1 tag=$2 C=$3 want=$4 trail=$5 got
    local D="$LOGS/dump-$tag.txt"
    python3 "$DUMP" "$C/cache/v4/control.log" >"$D" 2>&1
    got=$(grep -c '^rec\[' "$D")
    CHK_SIZE "$tag 控制日志记录条数（期望 $want，半截记录已截回）" "$got" "$want"
    if [ "$trail" = no ]; then
        CHK "$D" "$tag 控制日志无尾部残字节" '^# trailing bytes' absent
    else
        CHK "$D" "$tag 控制日志有尾部残字节（反证半截确实在盘上）" '^# trailing bytes' present
    fi
    echo "  记录清单: $D" | tee -a "$SUMMARY"
}

check_bytes_on_disk() { # 用 HIT 行的 fstat pre/post 证明 K 字节真的写进了文件
    local L=$1 tag=$2 pp pre post
    pp=$(grep -oE 'pre=[0-9]+ post=[0-9]+' "$L" | head -1 | sed -E 's/pre=([0-9]+) post=([0-9]+)/\1 \2/')
    pre=${pp% *}
    post=${pp#* }
    CHECKS=$((CHECKS + 1))
    if [ -n "${pp:-}" ] && [ "$post" -gt "$pre" ] 2>/dev/null; then
        say "  [judge] PASS  $tag 半截字节确实已落盘（fstat：pre=$pre → post=$post，多出 $((post - pre)) 字节）"
    else
        say "  [judge] FAIL  $tag 无法证明字节落盘（pre='${pre:-}' post='${post:-}'）"
        FAILS=$((FAILS + 1))
    fi
}

# 一整套"半截记录 + 回滚成功"的公共判据
check_torn_rollback_common() { # <log> <tag> <seen>
    local L=$1 tag=$2 seen=$3
    CHK "$L" "$tag 注入确实命中（短写+报错，seen=$seen）" \
        "\\[inject-sw\\] HIT write fd=[0-9]+ seen=$seen .*mode=short_then_err" present
    check_bytes_on_disk "$L" "$tag"
    CHK "$L" "$tag 提交失败且可点名（v4_control_write）" \
        '\[p1\] attack commit_target_ok=0 .*error=v4_control_write' present
    CHK "$L" "$tag 失败的检查点未混入 live 集合" '\[p1\] stats tag=after-attack live_checkpoints=2' present
    CHK "$L" "$tag 目标检查点未发布（读不到=v4_root_missing）" \
        '\[p1\] load name=target ok=0 .*error=v4_root_missing' present
    CHK "$L" "$tag 已提交 e1 不受连坐（逐字节一致）" '\[p1\] load name=e1 ok=1 .*match=1' present
    CHK "$L" "$tag 已提交 e2 不受连坐（逐字节一致）" '\[p1\] load name=e2 ok=1 .*match=1' present
    CHK "$L" "$tag RebuildIndex 成功（不得 CorruptControl/序号错）" '\[p1\] rebuild_after_inject ok=1' present
    CHK "$L" "$tag 重建后目标仍不发布（不复活）" '\[p1\] load name=target_rebuild ok=0' present
    CHK "$L" "$tag 重建后已提交 e2 仍逐字节一致" '\[p1\] load name=e2_rebuild ok=1 .*match=1' present
    CHK "$L" "$tag 无 CorruptControl / v4_control_sequence" 'CorruptControl|v4_control_sequence' absent
}

build_all
say "RUN_ID=$RUN_ID"
say "夹具: $FIX"
say "注入器: $SHIM"
say "临时夹具目录: $SCRATCH（TMPDIR=$TMPDIR）"
say "日志目录: $LOGS"
say ""

# =========================================================================
# C0 对照组：不注入
# =========================================================================
say "===== 场景 C0 对照组：同流程但**不注入**（逐字节一致 + rebuild ok）====="
C=$(newcase c0-control); L=$(logfile c0-control); : >"$L"
PHASE "$L" setup "$C"
PHASE "$L" attack "$C"
PHASE "$L" verify "$C" 1
CHK "$L" "C0 目标提交成功" '\[p1\] attack commit_target_ok=1'
CHK "$L" "C0 重开 target 逐字节一致（objects=2）" '\[p1\] load name=target ok=1 objects=2 .*match=1'
CHK "$L" "C0 重开 e1 逐字节一致" '\[p1\] load name=e1 ok=1 .*match=1'
CHK "$L" "C0 重开 e2 逐字节一致" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "C0 重开 after 逐字节一致" '\[p1\] load name=after ok=1 .*match=1'
CHK "$L" "C0 显式重建成功" '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "C0 无任何注入命中" '\[inject-sw\] HIT' absent
check_dump "$L" c0-control "$C" 16 no
say "  日志: $L"
say ""

# =========================================================================
# S0 真实短写（合法 POSIX 短写，调用方必须重试补齐）
# =========================================================================
say "===== 场景 S0 真实短写：第 1 次 write 只写 64 字节并返回 64（不报错）====="
C=$(newcase s0-short-only); L=$(logfile s0-short-only); : >"$L"
PHASE "$L" setup "$C"
inj_write "$L" 0 1 short 64 attack "$C"
CHK "$L" "S0 注入确实命中（真实短写 wrote=64 ret=64）" \
    '\[inject-sw\] HIT write fd=[0-9]+ seen=1 .*wrote=64 mode=short pre=' present
CHK "$L" "S0 调用方重试补齐，提交成功" '\[p1\] attack commit_target_ok=1'
PHASE "$L" verify "$C" 0
CHK "$L" "S0 target 逐字节一致（短写未造成半截）" '\[p1\] load name=target ok=1 objects=2 .*match=1'
CHK "$L" "S0 e2 逐字节一致" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "S0 RebuildIndex 成功" '\[p1\] rebuild_after_inject ok=1'
check_dump "$L" s0-short-only "$C" 12 no
say "  日志: $L"
say ""

# =========================================================================
# S1 短写后报错 @ OBJECT_BATCH（第 1 条记录）+ 后续提交/重建
# =========================================================================
say "===== 场景 S1 半截记录 @ OBJECT_BATCH（写 64 字节后 EIO，修复①应截回）====="
C=$(newcase s1-torn-object); L=$(logfile s1-torn-object); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 0 1 then 64 attack "$C"
A=$(size_of "$C/cache/v4/control.log")
say "  控制日志大小: 写前=$B 写后=$A（期望相等=已截回）"
CHK_SIZE "S1 ftruncate 已把文件截回写前长度" "$A" "$B"
PHASE "$L" verify "$C" 0
check_torn_rollback_common "$L" S1 1
check_dump "$L" s1-torn-object "$C" 8 no
PHASE "$L" commit-after "$C"
PHASE "$L" rebuild "$C"
PHASE "$L" reopen-load "$C"
CHK "$L" "S1 其后新提交成功（序号不冲突）" '\[p1\] commit_after ok=1' present
CHK "$L" "S1 其后再次 RebuildIndex 成功" '\[p1\] rebuild ok=1' present
CHK "$L" "S1 重建后旧检查点仍可读" '\[p1\] load name=rebuild_e2 ok=1 .*match=1' present
CHK "$L" "S1 重开后旧检查点仍可读" '\[p1\] load name=reopen_e2 ok=1 .*match=1' present
check_dump "$L" s1-torn-object-chain "$C" 12 no
say "  日志: $L"
say ""

# =========================================================================
# S2 短写后**重试也失败**（更贴近真实：短写返回 K，续写第 2 次 EIO）
# =========================================================================
say "===== 场景 S2 半截记录 @ OBJECT_BATCH：短写 64 字节成功 + 续写失败 ====="
C=$(newcase s2-torn-retry); L=$(logfile s2-torn-retry); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 0 2 retry 64 attack "$C"
A=$(size_of "$C/cache/v4/control.log")
say "  控制日志大小: 写前=$B 写后=$A（期望相等=已截回）"
CHK "$L" "S2 第 1 次命中是真实短写（wrote=64 ret=64）" \
    '\[inject-sw\] HIT write fd=[0-9]+ seen=1 .*wrote=64 mode=short pre=' present
CHK "$L" "S2 第 2 次命中（续写）直接 EIO" \
    '\[inject-sw\] HIT write fd=[0-9]+ seen=2 .*mode=retry_err .*ret=-1 errno=5' present
check_bytes_on_disk "$L" S2
CHK "$L" "S2 提交失败且可点名（v4_control_write）" '\[p1\] attack commit_target_ok=0 .*error=v4_control_write'
CHK "$L" "S2 失败的检查点未混入 live 集合" '\[p1\] stats tag=after-attack live_checkpoints=2'
CHK_SIZE "S2 ftruncate 已把文件截回写前长度" "$A" "$B"
PHASE "$L" verify "$C" 0
CHK "$L" "S2 目标检查点未发布" '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "S2 已提交 e1/e2 不受连坐" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "S2 RebuildIndex 成功" '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "S2 无 CorruptControl / v4_control_sequence" 'CorruptControl|v4_control_sequence' absent
check_dump "$L" s2-torn-retry "$C" 8 no
say "  日志: $L"
say ""

# =========================================================================
# S3 半截记录 @ COMMIT（发布点；OBJ+PREPARE 已落盘，COMMIT 半截被截回）
# =========================================================================
say "===== 场景 S3 半截记录 @ COMMIT 记录（最危险：对象与 PREPARE 已落盘）====="
C=$(newcase s3-torn-commit); L=$(logfile s3-torn-commit); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 2 1 then 64 attack "$C"
A=$(size_of "$C/cache/v4/control.log")
say "  控制日志大小: 写前=$B 写后=$A（期望 $((B + 8192)) = 保留 OBJ+PREPARE 两条完整记录，COMMIT 半截被截回）"
CHK "$L" "S3 注入确实命中（seen=3 = COMMIT 记录）" \
    '\[inject-sw\] HIT write fd=[0-9]+ seen=3 .*mode=short_then_err' present
check_bytes_on_disk "$L" S3
CHK "$L" "S3 提交失败且可点名" '\[p1\] attack commit_target_ok=0 .*error=v4_control_write'
CHK "$L" "S3 失败的检查点未混入 live 集合" '\[p1\] stats tag=after-attack live_checkpoints=2'
CHK_SIZE "S3 半截 COMMIT 已截回（只多出 OBJ+PREPARE 8192 字节）" "$A" "$((B + 8192))"
PHASE "$L" verify "$C" 0
CHK "$L" "S3 目标检查点未发布（无半截清单）" '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "S3 已提交 e1/e2 不受连坐" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "S3 RebuildIndex 成功（孤儿 PREPARE 未污染序号）" '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "S3 重建后目标仍不发布" '\[p1\] load name=target_rebuild ok=0'
CHK "$L" "S3 无 CorruptControl / v4_control_sequence" 'CorruptControl|v4_control_sequence' absent
check_dump "$L" s3-torn-commit "$C" 10 no
PHASE "$L" commit-after "$C"
PHASE "$L" rebuild "$C"
PHASE "$L" reopen-load "$C"
CHK "$L" "S3 其后新提交成功（序号严格递增）" '\[p1\] commit_after ok=1' present
CHK "$L" "S3 其后再次 RebuildIndex 成功" '\[p1\] rebuild ok=1' present
CHK "$L" "S3 重开后 e1/e2 仍逐字节一致" '\[p1\] load name=reopen_e2 ok=1 .*match=1' present
check_dump "$L" s3-torn-commit-chain "$C" 14 no
say "  日志: $L"
say ""

# =========================================================================
# S4 半截记录 @ METADATA（发布点之后的描述符投影）——预期暴露"报失败但已发布"
# =========================================================================
say "===== 场景 S4 半截记录 @ METADATA 记录（COMMIT 已发布之后的描述符）====="
C=$(newcase s4-torn-metadata); L=$(logfile s4-torn-metadata); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 3 1 then 64 attack "$C"
A=$(size_of "$C/cache/v4/control.log")
say "  控制日志大小: 写前=$B 写后=$A（期望 $((B + 12288)) = 保留 OBJ+PREPARE+COMMIT 三条完整记录）"
CHK "$L" "S4 注入确实命中（seen=4 = METADATA 记录）" \
    '\[inject-sw\] HIT write fd=[0-9]+ seen=4 .*mode=short_then_err' present
check_bytes_on_disk "$L" S4
CHK "$L" "S4 提交报失败" '\[p1\] attack commit_target_ok=0 .*error=v4_control_write'
CHK_SIZE "S4 半截 METADATA 已截回（只多出 OBJ+PREPARE+COMMIT 12288 字节）" "$A" "$((B + 12288))"
check_dump "$L" s4-torn-metadata "$C" 11 no
PHASE "$L" verify "$C" 0
CHK "$L" "S4 RebuildIndex 成功（日志本身可重建）" '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "S4 已提交 e2 不受连坐" '\[p1\] load name=e2 ok=1 .*match=1'
FIND "$L" "S4 提交报失败，但目标检查点其实已发布（可 Load 且逐字节一致）" \
    '\[p1\] load name=target ok=1 .*match=1'
python3 "$DBCHECK" "$C/cache/v4/catalog.sqlite3" "$TARGET_KEY" >>"$L" 2>&1
FIND "$L" "S4 投影撕裂：roots 有 target 且 live=1，但 checkpoints 清单没有 target" \
    '\[dbcheck\] .*target_root_live=1 target_checkpoint=0'
say "  日志: $L"
say ""

# =========================================================================
# S4b 交叉验证：用现成"整写失败（0 字节）"注入器打第 4 条记录
#     → 证明 S4 的"报失败但已发布"与短写工具无关，是产品在 METADATA 这个点上的既有语义
# =========================================================================
say "===== 场景 S4b 交叉验证：现成整写失败注入器打 METADATA（证明与短写无关）====="
C=$(newcase s4b-wholewrite-metadata); L=$(logfile s4b-wholewrite-metadata); : >"$L"
PHASE "$L" setup "$C"
env LD_PRELOAD=$REPO/evidence/async-commit-20260930/libinject-io.so INJECT_FN=write INJECT_ERRNO=5 \
    INJECT_SKIP=3 INJECT_COUNT=1 INJECT_PATH=control.log "$FIX" attack "$C" >>"$L" 2>&1
echo "rc=$?" >>"$L"
CHK "$L" "S4b 现成注入器命中（整条 write 失败，seen=4）" '\[inject\] FAIL write fd=[0-9]+ seen=4 errno=5' present
CHK "$L" "S4b 提交报失败" '\[p1\] attack commit_target_ok=0 .*error=v4_control_write' present
PHASE "$L" verify "$C" 0
FIND "$L" "S4b 整写失败下同样「报失败但目标已发布」→ 与短写工具无关" \
    '\[p1\] load name=target ok=1 .*match=1'
python3 "$DBCHECK" "$C/cache/v4/catalog.sqlite3" "$TARGET_KEY" >>"$L" 2>&1
FIND "$L" "S4b 整写失败下同样出现 roots 有 target / checkpoints 无 target 的投影撕裂" \
    '\[dbcheck\] .*target_root_live=1 target_checkpoint=0'
say "  日志: $L"
say ""

# =========================================================================
# N1/N2 反证：短写后报错 + **回滚（ftruncate）也失败** → 半截字节留在盘上
# =========================================================================
say "===== 场景 N1 反证：半截 100 字节 + 回滚失败（<记录头 128 字节）====="
C=$(newcase n1-norollback-100); L=$(logfile n1-norollback-100); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 0 1 then 100 --no-rollback attack "$C"
A=$(size_of "$C/cache/v4/control.log")
CHK "$L" "N1 半截写命中（100 字节）" '\[inject-sw\] HIT write fd=[0-9]+ seen=1 .*wrote=100 mode=short_then_err' present
CHK "$L" "N1 回滚（ftruncate）被注入为失败" '\[inject-sw\] HIT ftruncate .*-> -1 errno=5' present
CHK_SIZE "N1 半截字节留在盘上（写后 = 写前 + 100）" "$A" "$((B + 100))"
PHASE "$L" verify "$C" 0
CHK "$L" "N1 目标检查点未发布" '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "N1 已提交 e1/e2 仍可读" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "N1 不足一条记录头的残尾被容忍：RebuildIndex 成功" '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "N1 无 CorruptControl / v4_control_sequence" 'CorruptControl|v4_control_sequence' absent
check_dump "$L" n1-norollback-100 "$C" 8 yes
say "  日志: $L"
say ""

say "===== 场景 N2 反证：半截 200 字节（含完整 128 字节记录头）+ 回滚失败 + 之后继续提交 ====="
C=$(newcase n2-norollback-200); L=$(logfile n2-norollback-200); : >"$L"
PHASE "$L" setup "$C"
B=$(size_of "$C/cache/v4/control.log")
inj_write "$L" 0 1 then 200 --no-rollback attack "$C"
A=$(size_of "$C/cache/v4/control.log")
CHK "$L" "N2 半截写命中（200 字节，含完整记录头）" '\[inject-sw\] HIT write fd=[0-9]+ seen=1 .*wrote=200 mode=short_then_err' present
CHK "$L" "N2 回滚（ftruncate）被注入为失败" '\[inject-sw\] HIT ftruncate .*-> -1 errno=5' present
CHK_SIZE "N2 半截字节留在盘上（写后 = 写前 + 200）" "$A" "$((B + 200))"
check_dump "$L" n2-norollback-200 "$C" 9 yes
say "  注：探测器按 200 字节里的**完整记录头**（128 字节）跟进，把残尾当成第 9 条记录（physical=4096）；"
say "      文件实际只有 200 字节，故末尾报 trailing bytes —— 这正是「残尾看起来像一条记录」的危险形态。"
PHASE "$L" commit-after "$C"
CHK "$L" "N2 其后新提交仍报成功（追加在半截残尾之后）" '\[p1\] commit_after ok=1' present
PHASE "$L" rebuild "$C"
FIND "$L" "N2 回滚失败留下的残尾会让后续 RebuildIndex **永久失败**" \
    '\[p1\] rebuild ok=0 error=v4_control_record_digest'
say "  日志: $L"
say ""

# =========================================================================
say "========================================================================="
say "汇总：检查项 $CHECKS 条；脚本级未通过 $FAILS 条；复现的产品侧问题 $FINDINGS 条"
say "日志目录: $LOGS"
say "临时夹具目录: $SCRATCH"
if [ $FAILS -eq 0 ]; then
    say "脚本级判定: 全部通过（注入命中、回滚生效、未发布/不连坐/可重建均按预期）"
else
    say "脚本级判定: 有 $FAILS 条未通过（先区分是脚本/工具问题还是产品问题，见上方 [judge] FAIL）"
fi
[ $FINDINGS -gt 0 ] && say "产品侧: 复现 $FINDINGS 条问题（见上方 [finding]）"
exit 0
