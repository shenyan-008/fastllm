#!/usr/bin/env bash
# P1 系统调用级故障场景（ENOSPC=28）可重放脚本 —— v4 持久前缀缓存存储。
#
# 做法：用现成注入器 evidence/async-commit-20260930/libinject-io.so（LD_PRELOAD，只读注入，
# 不改产品代码），让 v4 存储在真实调用点上收到 ENOSPC，再用**独立进程**重开存储核对语义：
#   ① 失败的检查点不得发布（Load 失败 / 不进 live 集合）；
#   ② 不得出现"半截检查点"（Load 成功时对象集合必须逐字节完整）；
#   ③ 注入前已提交的检查点不受连坐；注入后仍能继续提交。
#
# 硬约束：所有临时夹具、日志都在本目录内；不写 /tmp；不改产品源码/测试/CMakeLists。
#
# 用法：  bash p1-syscall-failpoints.sh
#   可用 RUN_ID=<名字> 复用/指定运行目录（默认时间戳）。每次运行使用新的 case 目录，
#   不覆盖既有证据。
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
SHIM=$REPO/evidence/async-commit-20260930/libinject-io.so
FIX=$HERE/p1-store-failpoint-fixture
DUMP=$HERE/p1-dump-control-log.py
RUN_ID=${RUN_ID:-$(date +%Y%m%d-%H%M%S)}
SCRATCH=$HERE/scratch/$RUN_ID
LOGS=$HERE/logs/$RUN_ID
SUMMARY=$LOGS/summary.txt
DEFECTS=0
CHECKS=0

mkdir -p "$SCRATCH" "$LOGS"
: > "$SUMMARY"

say() { echo "$*" | tee -a "$SUMMARY"; }

# ---- 0. 编译夹具（只用已编译好的存储目标文件，不动 CMakeLists）----
build_fixture() {
    local objdir=$REPO/build-rewrite/CMakeFiles/disk_prefix_store_test.dir
    say "== 编译夹具 p1-store-failpoint-fixture =="
    /usr/bin/c++ -DFASTLLM_DISK_PREFIX_CACHE -DFASTLLM_DISK_PREFIX_CACHE_TESTING=1 \
        -I"$REPO/include" -I"$REPO/include/utils" -I"$REPO/third_party/json11" \
        --std=c++17 -O2 -pthread -o "$FIX" "$HERE/p1-store-failpoint-fixture.cpp" \
        "$objdir/src/utils/disk_prefix_cache.cpp.o" \
        "$objdir/src/utils/disk_prefix_format_v4.cpp.o" \
        "$objdir/src/utils/disk_prefix_legacy_v3_reader.cpp.o" \
        "$objdir/src/utils/disk_prefix_storage_config.cpp.o" \
        "$objdir/src/utils/disk_prefix_write_coordinator.cpp.o" \
        "$objdir/third_party/json11/json11.cpp.o" \
        -Wl,-rpath,/home/sy/miniconda3/lib -lcrypto /home/sy/miniconda3/lib/libsqlite3.so -pthread \
        > "$LOGS/build.log" 2>&1
    local rc=$?
    say "   build rc=$rc  $(sha256sum "$FIX" 2>/dev/null | cut -c1-16)"
    say "   被验证的产品目标文件（build-rewrite/disk_prefix_store_test.dir，可能与工作区源码不同步，因为别的子代理在改）："
    sha256sum "$objdir/src/utils/disk_prefix_cache.cpp.o" \
              "$objdir/src/utils/disk_prefix_format_v4.cpp.o" 2>/dev/null | sed 's/^/     /' | tee -a "$SUMMARY"
    [ $rc -eq 0 ] || { say "  夹具编译失败，见 $LOGS/build.log"; exit 2; }
}

# 普通进程阶段（无注入）：PHASE <logfile> <phase> [args...]
PHASE() { local log=$1; shift; "$FIX" "$@" >>"$log" 2>&1; echo "rc=$?" >>"$log"; }

# 注入进程阶段：INJ <logfile> <fn> <errno> <skip> <count> <pathsub> <phase> [args...]
INJ() {
    local log=$1 fn=$2 errno=$3 skip=$4 count=$5 pathsub=$6; shift 6
    env LD_PRELOAD="$SHIM" INJECT_FN="$fn" INJECT_ERRNO="$errno" INJECT_SKIP="$skip" \
        INJECT_COUNT="$count" INJECT_PATH="$pathsub" "$FIX" "$@" >>"$log" 2>&1
    echo "rc=$?" >>"$log"
}

# CHK <logfile> <描述> <正则> <present|absent>
CHK() {
    local log=$1 desc=$2 pat=$3 want=${4:-present} got
    if grep -qE "$pat" "$log"; then got=present; else got=absent; fi
    CHECKS=$((CHECKS + 1))
    if [ "$got" = "$want" ]; then
        say "  [judge] PASS  $desc"
    else
        say "  [judge] FAIL  $desc  (want=$want got=$got  pat='$pat')"
        DEFECTS=$((DEFECTS + 1))
    fi
}

newcase() { local tag=$1; local d=$SCRATCH/$tag; mkdir -p "$d"; echo "$d"; }

build_fixture
say "RUN_ID=$RUN_ID"
say "夹具: $FIX"
say "注入器: $SHIM"
say "临时夹具目录: $SCRATCH"
say "日志目录: $LOGS"
say ""

# =========================================================================
# 0. 对照组：无注入
# =========================================================================
say "===== 场景 C0 对照组：同流程但**不注入**（基线）====="
C=$(newcase c0-control); L=$LOGS/c0-control.log; : >"$L"
PHASE "$L" setup "$C"
PHASE "$L" attack "$C"
PHASE "$L" verify "$C" 1
CHK "$L" "对照组：目标检查点提交成功"      '\[p1\] attack commit_target_ok=1'
CHK "$L" "对照组：重开 e1 逐字节一致"       '\[p1\] load name=e1 ok=1 .*match=1'
CHK "$L" "对照组：重开 e2 逐字节一致"       '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "对照组：重开 target 逐字节一致（无半截）" '\[p1\] load name=target ok=1 objects=2 .*match=1'
CHK "$L" "对照组：显式重建成功"             '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "对照组：重建后 target 仍逐字节一致" '\[p1\] load name=target_rebuild ok=1 .*match=1'
CHK "$L" "对照组：重建后还能继续提交并读回"  '\[p1\] load name=after ok=1 .*match=1'
say "  日志: $L（可 grep 'inject' 确认本场景无注入行）"
say ""

say "===== 场景 C1 对照组：Compact（不注入）====="
C=$(newcase c1-control-compact); L=$LOGS/c1-control-compact.log; : >"$L"
PHASE "$L" setup "$C"
PHASE "$L" compact "$C"
PHASE "$L" reopen-load "$C"
CHK "$L" "对照组：Compact 成功"                '\[p1\] compact ok=1'
CHK "$L" "对照组：Compact 后 e1 仍逐字节一致"  '\[p1\] load name=same_process_e1 ok=1 .*match=1'
CHK "$L" "对照组：Compact 后 e2 仍逐字节一致"  '\[p1\] load name=same_process_e2 ok=1 .*match=1'
CHK "$L" "对照组：重开后 e1/e2 仍逐字节一致"   '\[p1\] load name=reopen_e2 ok=1 .*match=1'
say "  日志: $L"
say ""

# =========================================================================
# 1. ENOSPC 注入点①：数据写 write()
# =========================================================================
say "===== 场景 W1 write()=ENOSPC（数据批次写失败）====="
C=$(newcase w1-write); L=$LOGS/w1-write.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" write 28 0 1 control.log attack "$C"
PHASE "$L" verify "$C" 0
PHASE "$L" rebuild "$C"
CHK "$L" "W1 注入确实命中（[inject] FAIL write, seen=1）" '\[inject\] FAIL write fd=[0-9]+ seen=1 errno=28'
CHK "$L" "W1 提交失败且可点名（v4_control_write）" '\[p1\] attack commit_target_ok=0 .*error=v4_control_write'
CHK "$L" "W1 目标检查点未发布"                '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "W1 live 检查点数=2（未混入失败项）"  '\[p1\] stats tag=verify_open .*live_checkpoints=2'
CHK "$L" "W1 已提交 e1 不受连坐（逐字节一致）" '\[p1\] load name=e1 ok=1 .*match=1'
CHK "$L" "W1 已提交 e2 不受连坐（逐字节一致）" '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "W1 显式重建成功"                    '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "W1 重建后目标仍不发布（不复活）"     '\[p1\] load name=target_rebuild ok=0'
CHK "$L" "W1 重建后 e1/e2 仍可读"             '\[p1\] load name=e2_rebuild ok=1 .*match=1'
say "  日志: $L"
say ""

say "===== 场景 W2 对照：write()=ENOSPC 后**先继续提交**再重建 ====="
C=$(newcase w2-write-then-commit); L=$LOGS/w2-write-then-commit.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" write 28 0 1 control.log attack "$C"
PHASE "$L" commit-after "$C"
PHASE "$L" rebuild "$C"
CHK "$L" "W2 注入命中"                        '\[inject\] FAIL write fd=[0-9]+ seen=1 errno=28'
CHK "$L" "W2 后续提交成功"                    '\[p1\] commit_after ok=1'
CHK "$L" "W2 其后重建成功（无序号污染）"      '\[p1\] rebuild ok=1'
CHK "$L" "W2 重建后 e1/e2 仍可读"             '\[p1\] load name=rebuild_e2 ok=1 .*match=1'
say "  日志: $L"
say ""

# =========================================================================
# 2. ENOSPC 注入点②：数据同步 fdatasync()
# =========================================================================
say "===== 场景 S1 fdatasync()=ENOSPC（数据批次同步失败，紧跟显式重建）====="
C=$(newcase s1-fdatasync); L=$LOGS/s1-fdatasync.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" fdatasync 28 0 1 control.log attack "$C"
PHASE "$L" verify "$C" 0
CHK "$L" "S1 注入确实命中（[inject] FAIL fdatasync, seen=1）" '\[inject\] FAIL fdatasync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "S1 提交失败且可点名（v4_control_sync）" '\[p1\] attack commit_target_ok=0 .*error=v4_control_sync'
CHK "$L" "S1 重开后目标未发布（无半截清单）"  '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "S1 已提交 e1 不受连坐"              '\[p1\] load name=e1 ok=1 .*match=1'
CHK "$L" "S1 已提交 e2 不受连坐"              '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "S1 live 检查点数=2（未混入失败项）"  '\[p1\] stats tag=verify_open .*live_checkpoints=2'
CHK "$L" "S1 紧跟显式重建成功"                '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "S1 重建后目标仍不发布（不复活）"     '\[p1\] load name=target_rebuild ok=0'
say "  日志: $L"
say ""

say "===== 场景 S2 缺陷探针：fdatasync 失败后**先继续提交**再重建 ====="
C=$(newcase s2-fdatasync-then-commit); L=$LOGS/s2-fdatasync-then-commit.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" fdatasync 28 0 1 control.log attack "$C"
PHASE "$L" commit-after "$C"
PHASE "$L" rebuild "$C"
PHASE "$L" reopen-load "$C"
CHK "$L" "S2 注入命中"                        '\[inject\] FAIL fdatasync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "S2 目标提交失败"                    '\[p1\] attack commit_target_ok=0'
CHK "$L" "S2 其后提交仍报成功"                '\[p1\] commit_after ok=1'
CHK "$L" "S2 【缺陷判据】其后重建必须成功=失败即缺陷" '\[p1\] rebuild ok=1'
CHK "$L" "S2 已提交 e1 仍可读（旧索引未坏）"   '\[p1\] load name=reopen_e1 ok=1 .*match=1'
say "  日志: $L ；控制日志记录序列: $(python3 "$DUMP" "$C/cache/v4/control.log" 2>/dev/null | sed -n '2,12p' | tr '\n' '|')"
say ""

say "===== 场景 S3 变体：ENOSPC 打在 COMMIT 记录的 fdatasync（skip=2）====="
C=$(newcase s3-commit-sync); L=$LOGS/s3-commit-sync.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" fdatasync 28 2 1 control.log attack "$C"
PHASE "$L" verify "$C" 0
CHK "$L" "S3 注入确实命中（seen=3）"          '\[inject\] FAIL fdatasync fd=[0-9]+ seen=3 errno=28'
CHK "$L" "S3 提交报失败（可见）"              '\[p1\] attack commit_target_ok=0 .*error=v4_control_sync'
CHK "$L" "S3 开库即读：目标未发布（无半截）"  '\[p1\] load name=target ok=0'
CHK "$L" "S3 已提交 e1/e2 不受连坐"           '\[p1\] load name=e2 ok=1 .*match=1'
CHK "$L" "S3 修复①后：报失败的提交不得因重建而复活" '\[p1\] load name=target_rebuild ok=0'
CHK "$L" "S3 重建后已提交 e1/e2 仍逐字节完整"    '\[p1\] load name=e2_rebuild ok=1 .*match=1'
say "  注：修复①（2026-09-30）后，fdatasync 失败会把记录截回写前长度，因此该提交不再占用序号、"
say "      也不会在显式重建后复活——这是新的正确语义（旧判据曾期望「重建后能读回」）。日志: $L"
say ""

# =========================================================================
# 3. ENOSPC 注入点③：目录 fsync（三种位置）
# =========================================================================
say "===== 场景 D1 fsync(目录)=ENOSPC：首次 Open 创建 FORMAT 后同步目录 ====="
C=$(newcase d1-open-dir-fsync); L=$LOGS/d1-open-dir-fsync.log; : >"$L"
INJ "$L" fsync 28 0 1 "$(basename "$C")" prep "$C"
PHASE "$L" prep "$C"
PHASE "$L" setup "$C"
PHASE "$L" attack "$C"
PHASE "$L" verify "$C" 1
CHK "$L" "D1 注入确实命中（[inject] FAIL fsync, seen=1）" '\[inject\] FAIL fsync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "D1 首次 Open 必须失败（可见，fail-closed）"     '\[p1\] prep open_ok=0 error=cache_directory_fsync'
CHK "$L" "D1 不注入重开成功（无半残目录）"                '\[p1\] prep open_ok=1 error='
CHK "$L" "D1 之后可正常提交/读回"                        '\[p1\] load name=target ok=1 objects=2 .*match=1'
say "  日志: $L"
say ""

say "===== 场景 D2 fsync(目录)=ENOSPC：首次创建 control.log 时同步父目录 ====="
C=$(newcase d2-firstlog-dir-fsync); L=$LOGS/d2-firstlog-dir-fsync.log; : >"$L"
PHASE "$L" prep "$C"
INJ "$L" fsync 28 0 1 "$(basename "$C")" attack "$C"
PHASE "$L" verify "$C" 0
CHK "$L" "D2 注入确实命中（seen=1）"          '\[inject\] FAIL fsync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "D2 提交失败且点名（v4_control_dir_sync）" '\[p1\] attack commit_target_ok=0 .*error=v4_control_dir_sync'
CHK "$L" "D2 目标检查点未发布（live=0）"      '\[p1\] stats tag=verify_open .*live_checkpoints=0'
CHK "$L" "D2 重开后目标未发布"                '\[p1\] load name=target ok=0 .*error=v4_root_missing'
CHK "$L" "D2 紧跟显式重建成功、目标仍不发布"  '\[p1\] rebuild_after_inject ok=1'
CHK "$L" "D2 重建后目标仍不发布（不复活）"     '\[p1\] load name=target_rebuild ok=0'
say "  日志: $L"
say ""

say "===== 场景 D3 缺陷探针：首次建日志目录同步失败后**先继续提交**再重建 ====="
C=$(newcase d3-firstlog-then-commit); L=$LOGS/d3-firstlog-then-commit.log; : >"$L"
PHASE "$L" prep "$C"
INJ "$L" fsync 28 0 1 "$(basename "$C")" attack "$C"
PHASE "$L" commit-after "$C"
PHASE "$L" rebuild "$C"
CHK "$L" "D3 注入命中"                        '\[inject\] FAIL fsync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "D3 目标提交失败"                    '\[p1\] attack commit_target_ok=0'
CHK "$L" "D3 其后提交报成功"                  '\[p1\] commit_after ok=1'
CHK "$L" "D3 【缺陷判据】其后重建必须成功=失败即缺陷" '\[p1\] rebuild ok=1'
say "  日志: $L ；控制日志记录序列: $(python3 "$DUMP" "$C/cache/v4/control.log" 2>/dev/null | sed -n '2,10p' | tr '\n' '|')"
say ""

say "===== 场景 D4 fsync(目录)=ENOSPC：Compact 建新日志(.tmp)时同步父目录（skip=0）====="
C=$(newcase d4-compact-tmpdir); L=$LOGS/d4-compact-tmpdir.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" fsync 28 0 1 "$(basename "$C")" compact "$C"
PHASE "$L" reopen-load "$C"
PHASE "$L" rebuild "$C"
CHK "$L" "D4 注入确实命中（seen=1）"          '\[inject\] FAIL fsync fd=[0-9]+ seen=1 errno=28'
CHK "$L" "D4 Compact 报失败且点名（v4_control_dir_sync）" '\[p1\] compact ok=0 error=v4_control_dir_sync'
CHK "$L" "D4 Compact 失败后同进程 e1/e2 仍可读" '\[p1\] load name=same_process_e2 ok=1 .*match=1'
CHK "$L" "D4 重开后 e1/e2 仍可读（旧日志完好）" '\[p1\] load name=reopen_e1 ok=1 .*match=1'
CHK "$L" "D4 其后重建成功"                    '\[p1\] rebuild ok=1'
say "  日志: $L"
say ""

say "===== 场景 D5 缺陷探针：Compact rename 之后目录 fsync 失败（skip=1）====="
C=$(newcase d5-compact-postrename); L=$LOGS/d5-compact-postrename.log; : >"$L"
PHASE "$L" setup "$C"
INJ "$L" fsync 28 1 1 "$(basename "$C")" compact "$C"
PHASE "$L" reopen-load "$C"
PHASE "$L" rebuild "$C"
CHK "$L" "D5 注入确实命中（seen=2，rename 后的目录同步）" '\[inject\] FAIL fsync fd=[0-9]+ seen=2 errno=28'
CHK "$L" "D5 Compact 报失败（可见）"          '\[p1\] compact ok=0 error=v4_compact_dir_sync'
CHK "$L" "D5 失败原因仍点名目录同步"          'v4 compact: directory sync failed \(cache_directory_fsync\)'
CHK "$L" "D5 【缺陷判据】Compact 失败后旧检查点仍可读=不可读即连坐缺陷" \
    '\[p1\] load name=same_process_e1 ok=1 .*match=1'
CHK "$L" "D5 【缺陷判据】重开（无重建）后旧检查点仍可读" \
    '\[p1\] load name=reopen_e1 ok=1 .*match=1'
CHK "$L" "D5 显式重建可修复（恢复入口仍在）" '\[p1\] rebuild ok=1'
say "  日志: $L ；同进程读失败原因: $(grep -oE 'load name=same_process_e[12] ok=0[^ ]*.*error=[^ ]*' "$L" | head -1)"
say ""

say "========================================================================="
say "汇总：检查项 $CHECKS 条，未通过（缺陷/异常） $DEFECTS 条"
say "日志目录: $LOGS"
say "临时夹具目录: $SCRATCH"
[ $DEFECTS -eq 0 ] && say "总判定: 全部通过" || say "总判定: 存在 $DEFECTS 条未通过项（见上方 [judge] FAIL）"
exit 0
