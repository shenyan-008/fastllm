# Qwen3.8 27B FP8 + DFlash2 启动路径审计

审计日期：2026-10-05。当前工作区只读审查，分支为
`feat/qwen38-tp5-pp2-mtp`，HEAD `62050e70`（Qwen4 加载改动的代码提交为
`da5c8955`）。本次没有修改源码、没有编译、没有占用 GPU，也没有启动部署。27B 的
GPU 基线和 all-matrix 结果尚未取得，不能把下面的静态耗时推断当成速度收益。

## 真实输入和部署约束

只读读取了两个受保护模型目录的 `config.json`、Safetensors 索引和 Safetensors 头，不读
权重 payload：

| 输入 | 已核对事实 |
|---|---|
| target `/mnt/nvme/Qwen/Qwen3.8-27B-FP8` | `model_type=qwen3_5`，64 层，`hidden_size=5120`，`intermediate_size=17408`，FP8 E4M3 400 个张量、BF16 1199 个张量；索引 1606 个张量、66 个文件；头部 payload 合计 30,866,663,264 B，其中语言层 24,382,399,488 B。 |
| draft `/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2` | `DFlash2DraftModel`，5 层，`target_layer_ids=[5,19,33,47,61]`，`hidden_size=5120`，`intermediate_size=17408`，block size 8；单文件 81 个 BF16 张量，头部 payload 合计 3,848,808,960 B。 |
| 代码接线 | `src/model.cpp:4570-4636` 读取外部 DFlash 路径和全部 Safetensors 头；`src/model.cpp:4706-4725` 校验架构、写入 `dflash.*` 配置；不通过模型容量减法推断显存可行性。 |
| 用户固定形态 | TP 逻辑 target 0-3、draft 4（或物理 5-9 轮换时必须五卡完整空闲）；`max_batch=8`、`gpu_mem_ratio=0.96`、`low_gpu_mem`、prefix、KV FP8、`FASTLLM_DFLASH_TP_BACKBONE=force`、serving warmup 保持用户给定值。这里不替用户改参数。 |

前次 DFlash 经验中，TP5 草稿卡与 target 组重叠时曾因 `draftOwnDevice` 预留路径错误在
`dflash.layers.2.mlp.down_proj.weight` 加载阶段 OOM（`EXPERIENCE.md` 27B 记录，源码对应
`qwen3_5.cpp:9707-9808`）。这条是资源约束证据，不是本轮新实测；任何 GPU 轮次仍必须先走
门禁脚本并检查卡、磁盘和进程归属。

## 实际代码路径

### Safetensors 头、名称映射和读取

`CreateLLMModelFromHF` 的 HF 入口在 `src/model.cpp:4556-4637`。target 和 draft 的文件
集合先合并进同一个 `SafeTensors` 头读取；`tStartMs` 在 `:4635`，`tHeadersMs` 在
`:4637`。之后：

1. `Qwen3_5Model::GetTensorMap`（`src/models/qwen3_5.cpp:9163-9244`）把 DFlash 原始名
   `fc.weight`、5 层 `layers.N.*` 等映射成 `dflash.*` 名；DFlash 路径会跳过 target MTP
   名称（`:9233-9238`）。
2. `src/model.cpp:4117-4148` 为外部 DFlash 建立 `dflashReadTaskDict`；
   `:4223-4233` 在线程中执行 `CreateBuffer`、`CreateFromOriData` 和 `ClearBuffer`。
   这些读盘、缓冲和转换会进入通用 `buffer_*`/`file_io` 字段，但还没有 DFlash 专属分段。
3. DFlash 映射后的名称以 `dflash.` 开头，不能被
   `Qwen35MainLayerFromWeightName`（`qwen3_5.cpp:190-205`）识别为 target decoder layer。
   因此 `Qwen35StreamingCudaLoadGroup`（`:207-224`）不会把它们放入 64 个 target 层的
   streaming group；DFlash 数据进入通用 parallel weight load，随后在 auto warmup 后才做
   CUDA 准备。

### target dense FP8 的按层流式路径

`Qwen3_5Model::OnWeightsCreated`（`qwen3_5.cpp:26213-26267`）只有在以下条件同时满足时
打开 `streamingCudaLoadEnabled`：

- `num_experts <= 0`（该 27B target 是 dense）；
- `Qwen35DeviceMapAllCuda` 为真；
- `GetQwen35GPUForwardDevices` 成功；
- 多 GPU，或非 low-memory 且 KV 不在 CPU；
- 64 层所需 dense MLP 与 full/linear attention 张量完整。

启用后 `GetWeightLoadPriority`/`ShouldLoadWeightSeriallyBeforeOthers`
（`:26418-26464`）把 target layer 分为 priority `100000+layer` 的串行 group；
`OnWeightLoadGroupStarted` 只记录当前 group（`:26466-26482`）。group 完成时
`OnWeightLoadGroupFinished`（`:26586-26613`）调用：

- GDN 恢复（若需要）`RestoreGgufGdnWeights`；
- 单卡 `PrepareStreamingSingleCudaLayer`，或 TP `PrepareStreamingTpLayer`；
- lm_head 作为 group 64 单独 split。

`PrepareStreamingTpLayer`（`:25999-26210`）逐个执行 target attention/linear-attention、
MLP gate/up/down 的 `SplitMultiCudaWeight`，并执行 GDN、FP8/INT4 shard 准备。当前代码没有
包住该函数的 `uploadUs`、`uploadSplitUs`、`uploadRepackUs` 墙钟；全局 multicuda split
计数器虽然能看到 `splitCalls/splitAllocUs/splitPeerUs`，但不能单独闭合本层上传时间。

### DFlash 准备和 warmup 重复点

`PrepareMtpCudaServingWarmup`（`qwen3_5.cpp:9859-9993`）在 DFlash 模式选择
`Qwen35DFlashDraftDevice()` 或 target root，调用 `PrepareDFlashWeightsForDevice`
（`:9905`）和 `PrepareDFlashRotary`（`:9907`），再物化一页 paged attention workspace
用于 KV 校准（`:9947-9990`）。`PrepareDFlashWeightsForDevice`
（`:29175-29484`）包括：

- draft 独占卡防呆，非 draft 卡直接 return（`:29180-29192`）；
- deferred gateup/down 大权重，避免先把完整 tensor 放到 root（`:29201-29247`）；
- BF16→FP16 线性权重转换（`:29233-29252`）；
- fused KV/QKV view、5 层 draft attention/MLP 权重迁移（`:29258-29331`）；
- selector codebook 留 CPU（`:29371-29377`）；
- 可选 NVFP4 draft view/head 量化与布局（`:29378-29476`）；
- 最后设置 `dflashWeightsPrepared` 并调用 `PrepareDFlashBackboneTensorParallelWeights`
  （`:29478-29480`）。

`OnAutoWarmupFinished`（`:10059-10131`）再次调用 `PrepareMtpCudaServingWarmup`，随后在
非 CUDA graph DFlash 路径遍历所有 target/draft CUDA FP8 tensor，逐个调用
`FastllmCudaWarmupFp8E4M3Sm70`（`:10064-10105`），最后调用
`PrepareCudaServingAfterWarmup`（`:10107-10118`）并为每个设备建立 MTP paged pool。

`PrepareCudaServingAfterWarmup`（`:10814-11130`）还可能包含：

- graph/high-water 条件判断与 device 解析；
- 多个 batch 的 graph pre-capture 或 eager prefill warmup；
- batch/ragged 两轮 `ForwardGPU`（`:10969-11090`）；
- allocation-free serving 的大/中 reserve buffers（`:11096` 起）。

其余入口 `WarmupCudaServingHighWaterBuffers`（`:9996-10014`）和
`MaterializeCudaServingForFinalKvCalibration`（`:10016-10040`）也可能先调用
`PrepareMtpCudaServingWarmup`、清理 paged managers/big buffers 后再次进入 serving 准备。
`dflashWeightsPrepared`、`mtpCudaServingWarmupPrepared`、`cudaServingPrepared` 等 flag 会
短路部分重复工作，但当前没有分段计时，不能只凭调用次数估算重复成本。

## 当前已有计时的覆盖边界

`FASTLLM_LOAD_TIMING=1` 时，通用 HF loader 已有：

| 字段 | 覆盖范围 | 对 27B+DFlash 的解释 |
|---|---|---|
| `headers/sorted/tensorMap/filter/prepare/load` | 顶层阶段墙钟 | 包含 target + DFlash 头、映射和加载；无法区分 DFlash warmup。 |
| `buffer_calls/buffer_total/file_io/convert/pack/alloc_other` | SafeTensor 缓冲读取/转换 | 覆盖 `dflashReadTaskDict` 的 `CreateBuffer`；可作为读盘/CPU转换基线。 |
| `worker_sum/serial_groups/parallel_parts/budget_wait` | loader 线程累计或组墙钟 | `worker_sum` 是线程累计，不是启动墙钟；DFlash 通常在 parallel 部分。 |
| `split_calls/split_segments/split_bytes/split_alloc/split_peer` | multicuda 分片全局计数 | `PrepareStreamingTpLayer` 的 split 会进入这里，但没有 Qwen35 专属 `upload_split` 外层时间。 |
| `upload/upload_split/upload_repack` | 主要由 Qwen4 回调显式包围 | `qwen3_5.cpp` 当前没有对应 `ScopedLoadTimer`；不能读取为 27B target 上传总耗时。 |
| `repack:*` | Qwen4 NVFP4 Marlin | 27B dense FP8+DFlash 不走该 Qwen4 专家重排口径。 |

当前源码中没有覆盖以下高价值区间：

1. `PrepareStreamingTpLayer` 每层及其 `SplitMultiCudaWeight` 外层墙钟；
2. `PrepareDFlashWeightsForDevice` 的 move、BF16→FP16、fused views、NVFP4 copies、TP
   backbone；
3. `PrepareDFlashRotary`；
4. `FastllmCudaWarmupFp8E4M3Sm70` 的调用次数/总耗时；
5. `PrepareMtpCudaServingWarmup`、`OnAutoWarmupFinished` 和
   `PrepareCudaServingAfterWarmup` 的重复 warmup、eager/ragged prefill、reserve buffers。

下一轮若要插默认关闭计时，最小位点是：

- Qwen35 `OnWeightLoadGroupFinished`：按 `streamingGroup<block_cnt`、lm_head、callback
  总段包 `PrepareStreaming*`，只新增 Qwen35-specific counters；
- `PrepareMtpCudaServingWarmup`：分别包 `PrepareDFlashWeightsForDevice`、rotary、paged
  workspace；
- `OnAutoWarmupFinished`：包 FP8 SM70 遍历和 `PrepareCudaServingAfterWarmup`；
- `PrepareCudaServingAfterWarmup`：包每轮 eager/ragged `ForwardGPU` 和 reserve pool。

这些计时必须保持默认关闭，且字段注明“墙钟”或“线程累计”；不能把已有 Qwen4
`uploadUs` 字段直接冒充 Qwen35 上传耗时。

## 四证据约束图

| 证据 | 已核对内容 | 当前结论/限制 |
|---|---|---|
| 路径 | `model.cpp:4556-4637,4117-4148,4223-4233`；`qwen3_5.cpp:9163-9244,26213-26613,29175-29484,10059-10131` | target layer 串行上传与 DFlash parallel read/auto-warmup 分离；尚无端到端分段计时。 |
| 约束 | `qwen3_5.cpp:376-382,449-495,9711-9808`；`EXPERIENCE.md` 27B OOM/graph ERR | force 才开启多卡 DFlash backbone TP；draft 独占卡不可把权重记到 target reserve；CUDA graph+DFlash 在 SM75 上已有实测不可用记录。 |
| 内存 | Safetensors 头部 target 30.867 GB、DFlash 3.849 GB；代码中 reserve/FP16/NVFP4/view/paged/eager buffers 位点已列出 | 这些是源 payload/代码预算证据，不是当前部署峰值；必须由 runner 采 GPU/RSS/swap/host budget。禁止凭总容量减法下结论。 |
| 回退 | 当前仅读；HEAD `62050e70`，Qwen4 代码提交 `da5c8955`；下一轮只加默认关闭计时，改前保存工作区/库快照 | 无源码改动、无编译、无 GPU 轮次。若计时改动影响 ready/输出，用快照逐文件回退，不碰模型目录。 |

## 本轮可交付结论

现有通用 loader 计时足以回答“读盘/缓冲/整体 load”三项，但无法回答 27B+DFlash 的真正
上传与 warmup 大头。最可能需要先测的区间是按层 `PrepareStreamingTpLayer`、DFlash
`PrepareDFlashWeightsForDevice` 和 auto-warmup 后 FP8 SM70 预布局；这只是路径优先级，
不是未经实测的瓶颈断言。先取得同一 runner 的完整 all-matrix baseline，再用默认关闭的
最小分段计时补齐上述区间；不要移植 Qwen4 专家竞技场，也不要改 NUMA/缓存/预留策略来
代替测量。

