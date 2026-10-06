# 加载提速：第二轮调研（按症状找证据，非泛泛调研）

> 时间：2026-10-02。目的：上一轮的"合并磁盘小读"方案已被实机实测否掉（负优化、已回退）。
> 本轮不再自己推断，改为**先找与我们症状逐条对应的业界已解决问题**。
> 本机现状（实测）：启动 414 s = 元数据 91.3 s + 类型解析 9.6 s + **加载 303.2 s** + warmup 7.1 s。

---

## 证据 1（最强对应）：vLLM #31624 — ModelOpt 检查点 5+ 分钟才加载完

- 链接：https://github.com/vllm-project/vllm/issues/31624
- 标题原文：`[Bug]: ModelOpt Llama-4 Checkpoints Take 5+ minutes to load`
- **为什么和我们同类**：ModelOpt 正是产出我们这份 NVFP4 检查点的同一套量化工具。
- 原文症状："takes 5+minutes to load weights **even from CPU page cache**"
  → **即：瓶颈不在磁盘**，缓存命中也一样慢。这一条直接说明我上一轮把"磁盘读"当瓶颈是错的方向。
- 原文根因："the CPU tensor that we are going to load into the GPU tensor becomes
  **non-contiguous** due to this logic. As a result, when we eventually call `_copy()`
  from CPU->GPU we are calling this on a non-contiguous cpu tensor which takes
  **3-4s per weight**."
  → **每次 CPU→GPU 拷贝如果源张量不连续，单次耗时可到 3~4 秒**（不是毫秒）。
- 原文的有效做法："I simply immediately move the loaded_weight to the GPU.
  This makes the **gather happen on the GPU** which accelerates things a lot."
  → **把拼接/分片从 CPU 挪到 GPU**，或在 CPU 侧保证连续。

## 证据 2（直击我们那 91.3 s 元数据段）：vLLM PR #58791

- 链接：https://github.com/vllm-project/vllm/pull/58791
- 标题原文：`[Perf][MoE] RoutedExperts: O(1) Pre-Indexed Weight Mapping, Bulk 3D Loading Interface`
- 原文问题 1（**和我们的 91.3 s 元数据段高度对应**）：
  "For every incoming weight, `load_weights` **linearly scanned** the entire `expert_mapping`
  list (N_experts * projections, 256–1,024 items), performing **millions of string substring
  checks** on the Python interpreter thread. On 256+ expert checkpoints, this linear scanning
  **stalled the main thread for 45–90+ seconds per MoE layer**."
  → 修复：把映射**预索引成 O(1) 字典**，耗时"从秒级降到毫秒级"。
- 原文问题 2（**和我们的 303 s 加载段高度对应**）：
  "Loading pre-fused 3D expert weights previously unbound the tensor into individual 2D expert
  slices, issuing **separate small CUDA copies**. Issuing hundreds of fragmented 2D slice copies
  saturates the GPU command submission queue and degrades effective **Host-to-Device transfer
  rates from 50+ GiB/s down to <4 GiB/s**."
  → 修复：连续 3D 张量直接批量搬运（`can_bulk_load`）+ **主机 pinned 暂存池**，攒齐一层的切片后
  **一次性批量 DMA** 上卡。
- 顺带：问题 3 提到"为单个 2D 切片做 CPU→GPU 会迫使 PyTorch 反复临时分配显存，导致显存碎片与 OOM"
  → 与我们要守的 4 GiB 主机预算/RSS 线是同一类约束。

## 由此得到的两条候选方向（与上轮失败方案完全不同）

| 方向 | 对应本机现象 | 业界证据 | 风险 |
|---|---|---|---|
| **A. 元数据/映射热路径去字符串扫描**（预索引成 O(1) 查找；避免对 149k 张量逐个做字符串匹配） | 91.3 s 纯 CPU、不读一字节权重 | #58791 问题 1：线性扫描+百万次子串检查，per-layer 45~90 s | 低（不碰数据通路、不碰 GPU） |
| **B. 消除碎片化的逐张量 H2D 拷贝**（合并成连续批量，或把拼接/分片挪到 GPU；避免非连续源张量） | 303.2 s 加载段；#31624 证明缓存命中也可能 5+ 分钟 | #31624（非连续 CPU 张量单次拷贝 3~4 s）；#58791 问题 2（碎片小拷贝把 H2D 从 50+ 压到 <4 GiB/s） | 中（要动上传路径） |

## 还没做的关键测量（必须先做）

以上只是"业界同类问题的已知原因"，**不等于我们就是这两个原因**。开工前必须先量：

1. 那 **91.3 s** 里，各调用点（索引/映射构建、`GetWeightType`、`FindSafeTensorScaleTensorName`、
   `TryGetPackedInt4GroupInfo`、set/map 插入）各占多少 → 判断是否就是"字符串扫描"型开销。
2. 那 **303.2 s** 里，读盘 / CPU 类型转换 / H2D 上传各占多少 → 判断是否就是"碎片小拷贝"型开销。
3. 检查是否存在 **CPU 侧非连续张量**参与 H2D（对应 #31624 的 3~4 s/次）。

**方法**：加默认关闭的分段计时（不改变任何行为），跑**一次**部署（约 7 分钟）拿数字。
**判据**：只改量出来最大的那一处，再跑一次对照；不达标立刻回退。

## 参考链接汇总

- vLLM #31624（ModelOpt / 非连续 CPU 张量 / 3~4 s per weight）：https://github.com/vllm-project/vllm/issues/31624
- vLLM #58791（O(1) 预索引映射 + 批量 3D 加载 + pinned 暂存池）：https://github.com/vllm-project/vllm/pull/58791
- vLLM #48382（[Perf][Model Loader] Reload layout-preserving weights directly）：https://github.com/vllm-project/vllm/pull/48382
- HydraServe（冷启动阶段重叠、跨服务器分发，NSDI'26）：https://arxiv.org/abs/2502.15524
- 第一轮已调研（fastsafetensors / 大块读，**已实测否掉**）：见本目录 `LOAD-SPEEDUP-PLAN.md` §4.1
