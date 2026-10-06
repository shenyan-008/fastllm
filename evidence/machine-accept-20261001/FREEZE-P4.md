# P4 候选冻结 manifest（2026-10-01）

**本文件标志：产品代码到此冻结。此后任何产品改动都会作废本冻结，且必须重跑 P5 矩阵。**

## 1. 冻结候选指纹

| 对象 | 值 |
| --- | --- |
| 分支 | feat/ssd-write-core-v4 |
| commit | 729fc44640237855d81b674c9e0d93d209088425 |
| 产品库 build-rewrite/tools/ftllm/libfastllm_tools.so | 65d7791da88fd83e0829eaede55a537cd57c5bbd70410b3d232d84223e0829ee |
| include/utils/disk_prefix_cache.h | 6249e1ccc9ae9ae830f08dfc33fca700e6afd9d5e6388196668d8f3b21805aa5 |
| src/utils/disk_prefix_cache.cpp | f336c40548fcb810b1b12d553544b95834aa9fd35725b7c03a6f68aeff1470fb |
| src/models/qwen3_5_persistent.inc | 0886ecc0604edc5666c174e0980f328a71da4717655a584dc3546574da8ffc9c |
| src/utils/disk_prefix_format_v4.cpp | 03139dd9df0e963cdfceb52eb35cbe5334199b78c8d81eafbebdf9be2bd635cb |
| test/basic/test_disk_prefix_store_v4.cpp | 1ef9d87017dbf42e17611e7a58f0dbfc8b323fa49cca24dfdd9c8ff46b6bbde0 |

构建：make -j36、仅 SM75（CMAKE_CUDA_ARCHITECTURES=75）；master 未动、未 push。

## 2. 冻结前的 CPU 证据

- 7 个目标全构建成功、make_exit=0、0 个 error。
- ctest -R disk_prefix = **5/6**；唯一失败 packedReadReuse（base a9020bef 同断言，基线既有）。
- FASTLLM_TEST_ONLY_B7=1 = **PASS**（索引库损坏→改名留证→照日志重建）。
- FASTLLM_TEST_ONLY_CANCEL=1 = **PASS**。
- FASTLLM_TEST_ONLY_SHARED=1 = **PASS**（真实占用记账 + 同根共享 + 写侧并行）。

## 3. 冻结前的机器证据（同一库，额度自动取 8192 MiB）

见 machine-accept-20261001/SUMMARY.md：6 类场景全部 exit=0、**丢点全 0**、
独立审计 **19/19 目录通过**、acc-erase 实测 ERASE=20 且 live_roots 24→4、kill -9 后账本自洽。
其他：407 ms 安全版 97 样本实测（spec_hidden 中位 51.6 ms、写路径 ≈547→487.5 ms、零丢点）。

## 4. 本冻结版本**未覆盖**（不得宣称已完成）

- 真·断电/撕裂（仅有 kill -9 近似）；真·两个 OS 进程争用同一目录；
- 256K 上下文；额度打到上限的极端过载；真·服务层 EIO/ENOSPC（仅有存储层夹具注入）；
- **"极端过载时保最新"未达成**（路线 A：靠额度自动扩张兜住）。

## 5. P5/P6 待办

- P5：在同一冻结版本上跑满 §17.2 七行矩阵（含三路不同/相同前缀、多模态首中尾、v3+strict、shutdown）。
- P6：完整结果、资源清零、文档与经验提交。
- 250K：仅当前置全部通过且另获用户批准后执行一次。
