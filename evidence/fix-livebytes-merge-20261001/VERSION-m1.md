# 落版 m1（2026-10-01）

本文件把**当前这一版**固定下来：提交号 + 库/源码指纹 + 已验证结论 + 未达成项 + 下一步。
**不是最终交付版**（P5 矩阵与 250K 未做）。

## 1. 指纹

| 对象 | 值 |
| --- | --- |
| 分支 | feat/ssd-write-core-v4 |
| HEAD | 8a79bff25de8544d88f44eacd6581884afaf1631 |
| 产品库 build-rewrite/tools/ftllm/libfastllm_tools.so | 72019c03794b44e92b6eda0f6259c4acf4024fda63cda0a2f1f856efaa6ff59b |
| include/utils/disk_prefix_cache.h | 6249e1ccc9ae9ae830f08dfc33fca700e6afd9d5e6388196668d8f3b21805aa5 |
| src/utils/disk_prefix_cache.cpp | 6f9ade9634adc9e03952d6869ee81088e521f62fd52152910f442c555510f3c5 |
| src/models/qwen3_5_persistent.inc | 525d656c22307d8a1377c4f1a09b65297320797e4667d09c6836670d52fe56b2 |
| test/basic/test_disk_prefix_store_v4.cpp | 1ef9d87017dbf42e17611e7a58f0dbfc8b323fa49cca24dfdd9c8ff46b6bbde0 |

master 未动、未 push。

## 2. 本版已验证（有日志）

- 构建：make -j36 全 7 目标、make_exit=0、0 个 error、仅 SM75。
- ctest -R disk_prefix：**5/6**，唯一失败为基线既有 packedReadReuse（base a9020bef 同断言）。
- FASTLLM_TEST_ONLY_B7=1：**PASS**（索引库确认损坏 → 改名 *.corrupt-<ts> 留证 → 照控制日志重建）。
- FASTLLM_TEST_ONLY_CANCEL=1：**PASS**（取消后恰好一笔不可读、最新必可读、额度归还同口径、无牺牲者 fail-closed）。
- 真机 407 ms 安全版：97 样本，spec_hidden 中位 51.6 ms，写路径墙钟 ≈547→487.5 ms（−11%），线性段未拖慢，零丢点。
- 过载六档实测：2048 MiB 档 C=1/C=8 均 **0 丢点**；512 档 C=8 丢 20；目标负载 512 MiB 丢 5（且是**最新 5 个**）；256/128 MiB 丢 56/112。队列峰值恒 0。
- 已入档的多处修复：v4 记录顺序/尾部 fail-closed、在途记账、重建与压缩后"已用空间"真实、同根单 actor（OpenShared）、写侧复算默认打开（并修掉只引用条目被误判的潜伏缺陷）、默认主机预算 512→2048、B7 修复。
- 统一 runner + "每阶段前等 GPU5-9 显存回落"补丁：真实 dry-run 通过，两份副本逐字节一致。

## 3. 本版未达成（必须如实标注）

- **"极端过载时保最新、丢最旧"未实现**：三轮实现（store 取消 / actor committing 认领 + continue / 先取消后重试准入）在真机复跑中**三次结果逐项相同**（目标负载丢 5、极端丢 112，全部 host_budget_no_victim）。根因与三条路线见 DESIGN-cancel-oldest-pending.md §1–§9。
- 未覆盖的破坏性场景：真实掉电/撕裂、磁盘 EIO/ENOSPC、索引库自损坏、多进程抢同一目录。
- P4 冻结、P5 七行矩阵、P6、250K 均未做；新老 A/B 未做。

## 4. 下一步（已登记 todo）

1. 第一批：**额度自动扩张**（带上限与安全余量）+ **作废到"写最后一笔之前"**（保最新）。
2. 第二批：补四类破坏性测试（掉电/磁盘错/索引库自损坏/多进程），必须全过。
3. 第三批：真机重跑（16K/32K、并发、强杀、真实淘汰压缩）→ 新老 A/B → P4 冻结 → P5 矩阵 → P6 → 250K。
