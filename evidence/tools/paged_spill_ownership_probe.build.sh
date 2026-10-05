#!/usr/bin/env bash
set -euo pipefail
source /home/sy/miniconda3/etc/profile.d/conda.sh
conda activate fastllm6
task_root=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite
task_out="$task_root/build-rewrite/t0-page-ownership-20261006"
mkdir -p "$task_out"
cat > "$task_out/Makefile" <<'MAKE'
REPO := /mnt/nvme/LLM/0925/fastllm-ssd-rewrite
OUT := $(REPO)/build-rewrite/t0-page-ownership-20261006
LIBDIR := $(REPO)/build-rewrite/tools/ftllm
all: $(OUT)/paged_spill_ownership_probe
$(OUT)/paged_spill_ownership_probe: $(REPO)/evidence/tools/paged_spill_ownership_probe.cpp $(LIBDIR)/libfastllm_tools.so
	/usr/bin/c++ -std=c++17 -O2 -pthread -DUSE_CUDA -DUSE_NUMAS -DFASTLLM_DISK_PREFIX_CACHE -I$(REPO)/include -I$(REPO)/third_party/json11 -I$(REPO)/third_party/gguf $< -L$(LIBDIR) -lfastllm_tools -Wl,-rpath,$(LIBDIR) -o $@
MAKE
make -j36 -f "$task_out/Makefile"
