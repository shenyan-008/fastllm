#!/bin/bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite
cmake -DCMAKE_CUDA_ARCHITECTURES=75 .. > ../evidence/p1-failpoints-20260930/build-hostlimit.log 2>&1
echo "cmake_exit=$?" >> ../evidence/p1-failpoints-20260930/build-hostlimit.log
make -j36 disk_prefix_hostlimit_test >> ../evidence/p1-failpoints-20260930/build-hostlimit.log 2>&1
echo "make_exit=$?" >> ../evidence/p1-failpoints-20260930/build-hostlimit.log
echo "error_count=$(grep -ci 'error:' ../evidence/p1-failpoints-20260930/build-hostlimit.log)" >> ../evidence/p1-failpoints-20260930/build-hostlimit.log
mkdir -p p1-failpoint-tmp
TMPDIR=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/p1-failpoint-tmp timeout 300 ./disk_prefix_hostlimit_test > ../evidence/p1-failpoints-20260930/hostlimit-test.log 2>&1
echo "test_exit=$?" >> ../evidence/p1-failpoints-20260930/hostlimit-test.log
