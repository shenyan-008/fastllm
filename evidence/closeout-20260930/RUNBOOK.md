# 接手核对与操作清单

本文命令是后续获批实施的入口，本次文档任务没有执行这些构建或测试。

## 只读核对

在 /mnt/nvme/LLM/0925/fastllm-ssd-rewrite 执行：

```bash
git --no-optional-locks log --oneline -6
git branch --show-current
git --no-optional-locks status --short
git --no-optional-locks diff --stat
git --no-optional-locks diff --check
git --no-optional-locks diff -- include/utils/disk_prefix_cache.h src/utils/disk_prefix_cache.cpp src/utils/disk_prefix_format_v4.cpp test/basic/test_disk_prefix_store_v4.cpp
sha256sum build-rewrite/tools/ftllm/libfastllm_tools.so
ps -C make,cc1plus,nvcc,cicc,ftllm -o pid,ppid,etime,stat,args
ss -ltnp
nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader
```

ss/NVIDIA在沙箱报权限错误时不得宣称端口/GPU为空，按工具规则申请只读宿主机查询。不要使用pgrep -f或pkill -f。

## 构建与CPU测试

先确认同一build没有make，项目内临时目录存在；再在明确执行授权范围内运行长任务。日志用新的项目内文件并记退出码，不能覆盖既有日志。

```bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite
TMPDIR=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/.scratch-closeout-20260930/buildtmp \
CUDA_CACHE_PATH=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/.scratch-closeout-20260930/cuda-cache \
make -j36 fastllm_tools disk_prefix_store_test disk_prefix_cache_test \
disk_prefix_hostlimit_test disk_prefix_format_test disk_prefix_storage_test \
disk_prefix_coordinator_contract_test
```

实际长构建必须setsid nohup、stdin /dev/null、日志项目内；CMakeCache绑定本worktree，CUDA架构75。此次最终构建证据只有上述四个已构建目标，format/storage/coordinator须核对是否需重编。

```bash
TMPDIR=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/.scratch-closeout-20260930 \
FASTLLM_TEST_ONLY_CLOSEOUT=1 ./disk_prefix_store_test
TMPDIR=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/.scratch-closeout-20260930 \
ctest --output-on-failure -R disk_prefix
```

报告结果前核对：源码与二进制mtime、对应Built target、make_exit=0、error:计数、测试退出码。packedReadReuse单独报告。

## 故障注入

源码与旧脚本入口在 evidence/p1-failpoints-20260930/：p1-store-failpoint-fixture.cpp、shortwrite-inject.c、p1-syscall-failpoints.sh、shortwrite-scenarios.sh。当前版本尚未完成真实重放。

旧脚本会重编并覆盖已跟踪shim/fixture，不可直接运行后覆盖旧证据；新重放须独立输出目录。小夹具新顺序skip=2对应METADATA、skip=3对应COMMIT；真实模型写日志可能有多条OBJECT_BATCH，必须按记录类型和注入HIT定位，不能直接套skip值。真实短写返回K、写K后EIO、重试EIO、ftruncate失败分别核对文件字节、root/descriptor、重建、序号与后续追加。

## GPU采集

已有入口 /mnt/nvme/LLM/0925/测试/ssd_write_acceptance.py（此runner不足以单独证明最终durable门禁，见PERFORMANCE_CORRECTION.md）。后续确认完成计量后才采集：

- SSD_RUN=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4
- SSD_LIB=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so
- SSD_GPU_GROUP=1、SSD_PORT=8081、SSD_HASH_MODE=pool4、SSD_CPU_SAMPLE=0
- PYTHONDONTWRITEBYTECODE=1
- Python /home/sy/miniconda3/envs/fastllm5/bin/python
- 参数 --tag 全新tag --rounds 3 --sizes 16384 32768 --interval 2048或4096 --storage-version 4

SSD_RUN/SSD_LIB须canonical绝对路径；GPU5–9、一次一个服务、每轮新目录。保持原jobs=8、host_limit=2048MiB、TP4/FP8/DFlash和超时，不调参凑通过。仅停止自己保存的PID；停服后查端口和GPU，再做独立审计。主仓HEAD字段不能代替重写仓产品源码来源。

## 备份与回退

改前实现/9fc库在 build-rewrite/closeout-backup-20260930/。本次文档改前四个文件、当前六份源码快照、当前77a4库、implementation.diff在 evidence/closeout-20260930/docs-backup-20260930/。

DOCUMENT_BACKUP.json记录每个原文件、备份路径、长度、SHA；DOCUMENT_VALIDATION.json验证旧经验前缀未动。恢复覆盖必须另行批准和逐文件列范围，不直接reset、不删新增证据。
