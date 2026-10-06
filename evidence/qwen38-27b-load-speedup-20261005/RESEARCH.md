# Qwen3.8-27B-FP8 + DFlash2 启动提速调研（2026-10-05）

## 当前结论

本轮只做代码和第一手资料审查，没有编译、没有启动服务、没有占用 GPU，也没有本机 27B baseline，因此不宣称任何速度收益。当前工作区 HEAD 为 `62050e70`；目标是 Qwen3.5 dense 64 层 FP8 主模型，逻辑 TP0-3 + DFlash draft4，物理部署为五卡组中的空闲一组。启动参数和模型路径按交接保持不变。

最小可靠路径是先把启动过程拆成“按层主模型流式 TP”“DFlash 草稿设备准备”“SM75 FP8 小行重排”“最终 serving warmup”四段，再根据一次干净 baseline 的真实占比选一个候选。不能把别的机器或论文数字换算成本机收益。

当前代码已经有几个重要设计，后续应保持：

- 主模型 dense 路径在 `src/models/qwen3_5.cpp:26213-26267` 只在全部 CUDA、目标权重完整且满足设备条件时打开 `streamingCudaLoadEnabled`。
- `GetWeightLoadPriority` / `ShouldLoadWeightSeriallyBeforeOthers`（`:26418-26464`）把每个 decoder layer 和 `lm_head` 组成串行组；`OnWeightLoadGroupFinished`（`:26586-26680`）在组完成后调用 `PrepareStreamingSingleCudaLayer` 或 `PrepareStreamingTpLayer`，然后才释放本组临时主机页。
- TP 层准备（`:25999-26210`）对 attention/GDN/MLP 做分片；FP8 源仍是 FP8 和原始 scale，不应为了“统一”而先反量化或改成 FP16。
- 外置 DFlash 名称在 `src/models/qwen3_5.cpp:9191-9242` 映射为 `dflash.*`，主模型 FP8 dtype 规则不会自动把它变成 FP8；代码明确给 DFlash 线性权重使用 BF16。
- DFlash 准备顺序在 `src/models/qwen3_5.cpp:9859-9939`：`PrepareMtpCudaServingWarmup()` → `PrepareDFlashWeightsForDevice(device)` → `PrepareDFlashRotary(device)` →（非 CUDA graph 时）FP8 SM70 warmup → `PrepareCudaServingAfterWarmup()` → paged KV workspace。这个顺序是当前事实，不把“可以并行”当成已经证明的结论。
- `PrepareDFlashWeightsForDevice`（`:29175` 起）已将大 MLP 的 TP 源标记为 deferred，之后在 `PrepareDFlashBackboneTensorParallelWeights`（`:29486` 起）先 `SplitMultiCudaWeight`、再把 BF16 本地 shard 转成 FP16；这正是应保留的“先分片、后局部转换”顺序。

## 本机代码中的真实启动链和要观察的成本

### 1. Safetensors 读取与主模型按层流式 TP

`src/model.cpp:3890-3970` 将目标和外置 draft 的 safetensors 文件都加入 `SafeTensors`；`src/model.cpp:4781-4974` 依次完成文件头、tensor map、过滤、创建空权重、读取源张量，随后调用 Qwen3.5 `OnWeightsCreated`。主模型的每一层在 loader 组完成回调中执行：

1. `RestoreGgufGdnWeights`（仅 GGUF 相关时）；
2. `PrepareStreamingTpLayer(layer, devices, ratios)`；
3. 在 TP split/目标 CUDA 数据准备完成后返回 loader；
4. `malloc_trim(0)` 回收本组临时主机页。

对 FP8 HF checkpoint，最小观测字段应按层记录：`layer`、源张量 bytes、源 dtype、`PrepareGdn` 用时、`SplitMultiCudaWeight` 调用次数/bytes、每种 split 轴、H2D/peer copy 时间、目标 shard bytes、组回收时间。现有总计时 `headers/sorted/tensorMap/filter/prepare/load` 和 aggregate upload 只能定位大段，不能证明是哪一层或哪一种分片占时。

### 2. DFlash 草稿权重

外置 draft 的配置和 shard 在 `src/model.cpp:3880-3970` 读取，`GetTensorMap` 将 draft 名字映射到 `dflash.*`。当前代码的实际准备顺序如下：

1. 主模型层与 `lm_head` 已经按组进入 CUDA/TP；如果设置独立 draft 卡，`OnWeightLoadGroupFinished` 的 `lm_head` 组还会把完整 lm-head 复制到 draft 卡，并尝试 `FastllmCudaQuantizeLinearWeightNVFP4Block16`（`src/models/qwen3_5.cpp:26613-26669`）。
2. `PrepareMtpCudaServingWarmup` 选择 `FASTLLM_DFLASH_DRAFT_DEVICE`，调用 `PrepareDFlashWeightsForDevice`，再调用 `PrepareDFlashRotary`。
3. `PrepareDFlashWeightsForDevice` 先移动小的 root/norm/selector/KV 权重；对 DFlash backbone TP 请求，跳过 deferred MLP 的整块移动，改在 `PrepareDFlashBackboneTensorParallelWeights` 中按 gateup/down 成对分片；若配置要求，逐本地 shard 做 BF16→FP16。
4. 非 CUDA graph 时，`OnAutoWarmupFinished` 遍历当前模型中符合 `FP8_E4M3`、二维、尚未 `IsRepacked` 且行数适合 SM70 的 CUDA 权重，调用 `FastllmCudaWarmupFp8E4M3Sm70`（`:10059-10105`）。该函数是一次性 layout/scale 重排，不是模型权重格式转换。
5. 最后才进入 `PrepareCudaServingAfterWarmup` 和 paged KV 校准。

应分别计时 DFlash 的：`move root`、`lm-head NVFP4 copy/quant`、`backbone TP split`、本地 BF16→FP16、`PrepareDFlashRotary`、FP8 SM70 重排、serving warmup。还要记录每张物理卡在每个子阶段的 free/used 显存和 host RSS/swap。否则无法判断“草稿准备慢”究竟是读盘、CPU copy、TP split、FP8 重排还是显存分配。

### 3. 目前没有本机 baseline

本报告不填 ready/load 数字。下一轮 baseline 必须落盘：

- 启动库 SHA、分支、锁定命令、模型/draft 路径和完整环境参数；
- `headers/sorted/tensorMap/filter/prepare/load`；
- 每层 streaming group 的 wall time 和 source bytes；
- DFlash 五个准备子阶段及 FP8 重排 calls/eligible/repacked/skipped/rows/bytes；
- 每卡 free/used 峰值、host RSS 峰值、swap、CUDA 错误；
- 目标请求输出、DFlash 接受/拒绝统计、usage 和 finish reason。

## 第一手成熟来源一：NVIDIA CUDA Best Practices

- URL：<https://docs.nvidia.com/cuda/cuda-c-best-practices-guide/index.html>
- 官方网页快照：`research/nvidia_best_practices.html`；文本快照：`research/nvidia_best_practices.txt`；文本 SHA256：`34ba0a1fb3bb703e6aacfbc8cdd2e4f615e57f781f79aa133deb2e6970acdf3`。
- 原文（文本快照约第 374 行）：多个小传输的固定开销较大，把非连续区域先打包再一次传输通常更快。
- 原文（约第 380、382 行）：pinned memory 可提高主机到设备带宽，但过量使用会伤害系统性能；`cudaMemcpyAsync` 要求 pinned host memory。
- 原文（约第 389 行）：要让 copy 与 compute overlap，需要设备具备并发 copy/compute 能力、pinned host memory，以及不同的非默认 CUDA stream；应检查 `cudaDeviceProp.asyncEngineCount`。

适用到本机的边界：Qwen3.5 当前源缓冲是普通 loader 分配的主机内存，不能只把 `cudaMemcpy` 替换为 `cudaMemcpyAsync`。若做两槽流水线，必须同时设计有界 pinned slot、CUDA event 生命周期和 `StreamingLoadBudget` 预算，并先在 SM75 实机查证 `asyncEngineCount`；否则会增加内存和同步风险。

## 第一手成熟来源二：SGLang 固定提交的有界后台预取

- 仓库提交：`503b8985401b6261158fc162bfd082689e3bce2e`。
- 文件：<https://github.com/sgl-project/sglang/blob/503b8985401b6261158fc162bfd082689e3bce2e/python/sglang/srt/model_loader/weight_utils.py>
- 快照：`research/sglang_weight_utils.py`，SHA256：`4d2449d1e2a1c1be97c057fd86ad3a7a6e53a89e88ea9ec9b420c8868749760b`。
- 原文/实现（约 `:919-931`）：预取按 16 MiB 块顺序读取，并通过 cancel event 可中断。
- 原文/实现（约 `:934-979`）：prefetch handle 有 `wait/cancel/stop/timeout/errors` 生命周期，不把后台线程当成无边界 fire-and-forget。
- 原文/实现（约 `:981-1065`）：按 node-local rank 分配 shard，后台线程使用有限 `num_threads`，并通过 pending future 窗口推进。

适用到本机的边界：这证明了“有限窗口、可取消、按节点分工”的工程结构；它没有证明本机 NVMe 的性能收益。当前项目此前已经实测整文件/64 MiB 大窗口预读在真实 TP5 加载中严重变慢，已记录于 `EXPERIENCE.md`，因此不能照搬全文件预读。若未来只做主模型按层 overlap，窗口必须是固定一层或更小，并由 `StreamingLoadBudget` 硬限制，观察磁盘瞬时吞吐、读等待、source slot 峰值后再决定。

## 第一手成熟来源三：vLLM 的内存条件式预取

- 仓库提交：`92044241a02f05de51420d654daf669de20b4691`。
- 文件：<https://github.com/vllm-project/vllm/blob/92044241a02f05de51420d654daf669de20b4691/vllm/model_executor/model_loader/weight_utils.py>
- 快照：`research/vllm_weight_utils.py`，SHA256：`7d2573931b9684147b17018c1f6de318eea1c105556ffea03154201a72418afd`。
- 原文/实现（约 `:1053-1117`）：只有在文件系统和内存条件满足时自动预取；`fits_in_ram` 以 checkpoint 总大小不超过可用 RAM 的 90% 为条件，显式请求但超限时也警告可能 OOM。
- 原文/实现（约 `:942-1031`）：后台预取使用可配置块大小、线程数和日志/线程生命周期。

适用到本机的边界：当前模型是本地 NVMe，不应因为 vLLM 支持 prefetch 就默认开启；要先记录两个模型目录总字节数和 `MemAvailable`。即使满足 90% 条件，也不能推导本机收益，因为当前 loader 同时在做 FP8 TP split 和 DFlash 独立设备准备。该来源支持“有界/条件式”原则，不支持全文件预读收益承诺。

## 候选方案排序（无收益承诺）

### 候选 0：先做分段审计，不改行为

这是进入任何优化前的必要步骤。建议在已有 `FASTLLM_LOAD_TIMING` 下增加默认关闭字段：

- `qwen35_stream_group[layer]`: source bytes、group wall、GDN、attention split、MLP split、release；
- `dflash_prepare`: root move、lm-head copy/quant、backbone split、local BF16→FP16、rotary；
- `fp8_sm70`: eligible、skipped、repacked、rows、bytes、CUDA time；
- `serving_warmup`: target warmup、DFlash warmup、paged KV calibration；
- 每阶段 GPU free/used、host RSS/swap、CUDA error。

审计目标是判定 ready 时间到底落在读/CPU转换/H2D/TP split/FP8重排/warmup 哪一段；`load` 总数不能直接当成任一段的可优化时间。

### 候选 1：有界按层“读下一层 + 当前层 TP split”流水线

仅当 baseline 证明当前层 split/H2D 等待磁盘且 host/GPU 余量允许时考虑。最小实现是一个两槽 ring：当前层进入 `PrepareStreamingTpLayer` 时，后台只读下一层所需 source bytes；每个槽受现有 host budget 约束，不能预读整 shard，更不能将 DFlash draft 也混进同一槽。若使用 `cudaMemcpyAsync`，先为槽提供 pinned host memory、非默认 stream 和 event，等 event 完成才释放槽。

可靠性边界：FP8 数据、block scale、GDN 重排和 TP scheme 必须逐字节/逐 shard 等价；任何 RSS、预算、显存峰值增加或磁盘竞争导致 ready 变慢都不采用。由于当前代码在 `OnWeightLoadGroupFinished` 中串行完成一层后才进入下一组，先做观测再决定是否值得扩大生命周期，不能只凭“异步可重叠”推断收益。

### 候选 2：DFlash 准备去重/一次化（优先审计，不先重排顺序）

代码已有 `dflashWeightsPrepared`、`dflashWeightsPreparedDevice` 和 `dflashTpBackbonePrepared` 状态。先统计 `PrepareDFlashWeightsForDevice`、`PrepareDFlashRotary`、`PrepareDFlashBackboneTensorParallelWeights` 的实际调用次数及每次 bytes；如果多次调用发生在同一次启动，才考虑把已完成子阶段做显式一次化。当前源码会在 `AppendDFlashTargetHidden` 等运行路径再次调用 `PrepareDFlashWeightsForDevice`，其内部状态应保证不重复搬运；不能在没有调用证据时擅自改顺序。

必须保持当前外置 draft 顺序：主模型目标层/lm_head 分组准备 → draft 卡 root 权重和 TP MLP 准备 → draft rotary → FP8 SM70 layout warmup → serving warmup。若想让物理卡4与目标卡0-3并行，必须先证明两个阶段不共享正在修改的 `weight.weight`、CUDA context、allocator 或 NCCL 状态；本轮没有这条证据，不建议直接并行。

### 候选 3：FP8 SM75 小行重排的精确集合

`FastllmCudaWarmupFp8E4M3Sm70` 自身只接受 FP8、二维、CUDA、行数在 SM70 重排范围内且尚未布局化的权重（`src/devices/cuda/linear/fastllm-linear-fp8.cu:1762-1770`）。当前调用循环遍历所有模型权重后再由函数过滤；先用 `eligible/repacked/skipped/rows/bytes` 证明遍历或重排成本，才能考虑把集合限制到实际 DFlash 多行调用会用到的 target weights。不能删掉重排，也不能在 CUDA graph 模式下为了“加速”打开额外 trace/graph capture；交接明确要求保持图模式默认行为。

### 不优先：元数据索引和全文件预取

DFlash `GetTensorMap` 对 draft layer 只做最多 `dflashLayers`（本配置为 5）次前缀匹配，除非 baseline 明确显示它占主要时间，否则不优先。全文件/大窗口预取已有本机负优化记录，明确排除。

## 真实验证门槛

没有 baseline 之前不改代码。取得 baseline 后，一次只选一个候选，且每轮保存完整日志、库 SHA、工作树、GPU/CPU 资源快照和速度历史。

候选只有同时满足以下条件才可保留：

- `startup.ready` 严格低于当前 baseline；更慢、超时、显存门禁失败或模型不可用的版本不采用；
- 主模型 FP8 权重和 DFlash BF16/FP16/NVFP4 运行路径可用，CUDA 错误为 0；
- 固定 prompt 与 `测试/prompt.txt` 输入输出无乱码、内容可解析；DFlash 的 accepted/rejected 统计符合配置，不能把“accepted=0”一概判错；
- 所有目标 GPU 无外部占用，且实测 GPU free/used 峰值、host RSS/swap、启动期间磁盘读增量均保存；
- 不引入 CUDA graph trace，不改变 `max_batch=8`、`gpu_mem_ratio=.96`、KV FP8、low-gpu、NUMA27、DFlash TP backbone 和 serving warmup 默认参数。

## 证据索引

`research/sources.json` 保存本轮代理访问的 URL、固定提交、文件大小和 SHA256；源码/文档快照包括 `nvidia_best_practices.{html,txt}`、`sglang_weight_utils.py`、`vllm_weight_utils.py` 及对应 commit JSON。除本报告及 `research/` 子目录外，本任务未修改引擎、脚本、构建产物、模型或 GPU 状态。
