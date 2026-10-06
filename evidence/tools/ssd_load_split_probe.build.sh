# ssd_load_split_probe 的构建脚本（T0 只读探针，不属于产品构建）。
# 用法：bash evidence/tools/ssd_load_split_probe.build.sh
# 依项目规则 AGENTS.md：编译必须 36 线程（-j36）。本探针不涉及 CUDA 代码生成，
# 故 --cuda-arch 不适用；真机服务仍按 -DCMAKE_CUDA_ARCHITECTURES=75 由既有 build 目录产出。
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
OUT="$ROOT/build-rewrite/t0-load-split"
mkdir -p "$OUT/obj"

CXX=${CXX:-/usr/bin/c++}
CONDA_INCLUDE=${CONDA_INCLUDE:-/home/sy/miniconda3/include}
CONDA_LIB=${CONDA_LIB:-/home/sy/miniconda3/lib}

SRCS="
$ROOT/evidence/tools/ssd_load_split_probe.cpp
$ROOT/src/utils/disk_prefix_write_coordinator.cpp
$ROOT/src/utils/disk_prefix_cache.cpp
$ROOT/src/utils/disk_prefix_format_v4.cpp
$ROOT/src/utils/disk_prefix_legacy_v3_reader.cpp
$ROOT/src/utils/disk_prefix_storage_config.cpp
$ROOT/third_party/json11/json11.cpp
"

FLAGS="-DFASTLLM_DISK_PREFIX_CACHE -DUSE_CUDA -DUSE_NUMAS \
 -I$ROOT/include -I$ROOT/include/utils -I$ROOT/include/models -I$ROOT/include/blocks \
 -I$ROOT/include/devices/cpu -I$ROOT/include/devices/disk \
 -I$ROOT/third_party/json11 -I$ROOT/third_party/gguf -I$ROOT/third_party/flashinfer \
 -I$ROOT/include/devices/cuda -I$ROOT/include/devices/multicuda -I$ROOT/include/devices/numas \
 -isystem $CONDA_INCLUDE -pthread --std=c++17 -O2 -march=native -O3 -DNDEBUG"

# 生成 Makefile：逐文件编译 + 36 线程（满足 AGENTS.md 的 -j36 要求）
{
  echo "CXX := $CXX"
  echo "FLAGS := $FLAGS"
  echo "OUT := $OUT"
  echo
  echo "all: \$(OUT)/ssd_load_split_probe"
  echo
  for src in $SRCS; do
    obj="$OUT/obj/$(basename "$src").o"
    echo "$obj: $src"
    echo -e "\t\$(CXX) \$(FLAGS) -c $src -o \$@"
    echo
  done
  objs=""
  for src in $SRCS; do objs="$objs $OUT/obj/$(basename "$src").o"; done
  echo "\$(OUT)/ssd_load_split_probe:$objs"
  echo -e "\t\$(CXX) $objs -L$CONDA_LIB -lssl -lcrypto -lsqlite3 -Wl,-rpath,$CONDA_LIB -o \$@"
} > "$OUT/Makefile"

echo "[build] $(date '+%F %T') make -j36 -f $OUT/Makefile"
make -j36 -f "$OUT/Makefile"
echo "[build] $(date '+%F %T') rc=$? 产物：$OUT/ssd_load_split_probe"
ls -l "$OUT/ssd_load_split_probe"
sha256sum "$OUT/ssd_load_split_probe"
