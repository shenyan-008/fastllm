#!/usr/bin/env bash
# routeb_probe 的构建脚本（临时验证程序，不属于产品构建）。
# 用法：cd build-rewrite && bash routeb_probe.build.sh
set -euo pipefail
cd "$(dirname "$0")"
CXX=${CXX:-/usr/bin/c++}
CONDA_INCLUDE=${CONDA_INCLUDE:-/home/sy/miniconda3/include}
CONDA_LIB=${CONDA_LIB:-/home/sy/miniconda3/lib}
"$CXX" -DFASTLLM_DISK_PREFIX_CACHE -DUSE_CUDA -DUSE_NUMAS \
  -I../include -I../include/utils -I../include/models -I../include/blocks \
  -I../include/devices/cpu -I../include/devices/disk \
  -I../third_party/json11 -I../third_party/gguf -I../third_party/flashinfer \
  -I../include/devices/cuda -I../include/devices/multicuda -I../include/devices/numas \
  -isystem "$CONDA_INCLUDE" -pthread --std=c++17 -O2 -march=native -O3 -DNDEBUG \
  write_shape_probe.cpp \
  ../src/utils/disk_prefix_write_coordinator.cpp \
  ../src/utils/disk_prefix_cache.cpp \
  ../src/utils/disk_prefix_format_v4.cpp \
  ../src/utils/disk_prefix_legacy_v3_reader.cpp \
  ../src/utils/disk_prefix_storage_config.cpp \
  ../third_party/json11/json11.cpp \
  -L"$CONDA_LIB" -lssl -lcrypto -lsqlite3 -Wl,-rpath,"$CONDA_LIB" \
  -o write_shape_probe
echo "built write_shape_probe"
