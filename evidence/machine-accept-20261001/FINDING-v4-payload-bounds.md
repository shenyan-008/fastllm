# 取证：为什么随机流量会丢检查点（`v4_record_payload_bounds`），2026-10-01

## 现象
`random-seg-r1` 真机跑出 7 次 `write_skipped: reason=v4_record_payload_bounds`，其中：
`tokens=53248` ×1、`tokens=6144` ×6（`tokens=` 是检查点跨度 job.length）。

## 代码链（逐环有据）
1. **跨度不固定为 1 个 interval**：`src/models/qwen3_5_persistent.inc:1133`
   `bool checkpoint = length % CheckpointInterval() == 0 || ctx->inputTokens - length < chunk;`
   ⇒ 只要 `length` 落在 interval（默认/显式 2048）的整数倍上就打检查点；prefill 循环一次推进多长，
   跨度就是多长（实测日志里 prefill 一次到 6144/7496，于是产生 tokens=6144 的检查点）。
2. **v4 单条记录载荷硬上限 16 MiB**：`include/utils/disk_prefix_format_v4.h:30`
   `constexpr uint64_t kMaxPackedPayloadBytes = 16ull << 20;`
3. **超限即拒写**：`src/utils/disk_prefix_format_v4.cpp:714`（`AppendRecordToFile`）；
   读侧同限 `:168`。
4. **拒写被如实上报**：`src/models/qwen3_5_persistent.inc:1683` 打印 `write_skipped`（可见地放弃，非静默）。

## 量化（含推算，标注清楚）
- 实测推算：上轮 P5 审计 `object_bytes = 6,011,085,876 B`，24 根 × 每根 16 个检查点
  ⇒ 每个 2048-token 检查点约 **15.7 MB**，**离 16 MiB 上限只剩约 2.5%**。
- 线性推算：6144-token 一笔约 **47 MB** ⇒ 必然超限被拒（与实测 6 次吻合）。

## 结论（区分事实与判断）
- **事实**：跨度>2048 的检查点在本格式下**写不进去**；2048 跨度的余量也只有约 2.5%。
- **判断（待用户裁定是否算缺陷）**：`length % interval == 0` 允许跨度成倍增长，而记录格式上限固定 16 MiB，
  两者不匹配 ⇒ 长上下文下会成批丢检查点。修法有二：①把跨度钳到 1 个 interval；②提高/分片记录载荷上限。
- **注意**：这**不是** v4 写核心的"原子性/一致性"缺陷——被拒的检查点不会留下半截数据，也不影响已提交检查点的可恢复性；
  它是"覆盖度"问题（某些位置永远不进 SSD 缓存）。

## 与我脚本 bug 的区分
- 每阶段空转 180 秒 = **脚本**等待口径错误（见 `RANDOMSEG-RUN1-VOID.md`）。
- 本文件所述跳过 = **源码侧边界**。
