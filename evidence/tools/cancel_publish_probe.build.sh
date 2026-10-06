#!/usr/bin/env bash
# cancel_publish_probe 的构建脚本（T0 store 级回归探针，不属于产品构建）。
# 用法：bash evidence/tools/cancel_publish_probe.build.sh [输出路径]
# 默认输出：<repo>/build-rewrite/cancel_publish_probe
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="${1:-$REPO/build-rewrite/cancel_publish_probe}"

CXX=${CXX:-/usr/bin/c++}
CONDA_INCLUDE=${CONDA_INCLUDE:-/home/sy/miniconda3/include}
CONDA_LIB=${CONDA_LIB:-/home/sy/miniconda3/lib}

"$CXX" -DFASTLLM_DISK_PREFIX_CACHE -DUSE_CUDA -DUSE_NUMAS \
  -I"$REPO/include" -I"$REPO/include/utils" -I"$REPO/include/models" -I"$REPO/include/blocks" \
  -I"$REPO/include/devices/cpu" -I"$REPO/include/devices/disk" \
  -I"$REPO/third_party/json11" -I"$REPO/third_party/gguf" -I"$REPO/third_party/flashinfer" \
  -I"$REPO/include/devices/cuda" -I"$REPO/include/devices/multicuda" -I"$REPO/include/devices/numas" \
  -isystem "$CONDA_INCLUDE" -pthread --std=c++17 -O2 -march=native -DNDEBUG \
  "$HERE/cancel_publish_probe.cpp" \
  "$REPO/src/utils/disk_prefix_write_coordinator.cpp" \
  "$REPO/src/utils/disk_prefix_cache.cpp" \
  "$REPO/src/utils/disk_prefix_format_v4.cpp" \
  "$REPO/src/utils/disk_prefix_legacy_v3_reader.cpp" \
  "$REPO/src/utils/disk_prefix_storage_config.cpp" \
  "$REPO/third_party/json11/json11.cpp" \
  -L"$CONDA_LIB" -lssl -lcrypto -lsqlite3 -Wl,-rpath,"$CONDA_LIB" \
  -o "$OUT"
echo "built $OUT"
