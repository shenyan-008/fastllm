# Qwen3.8-Flash-Next NVFP4：TP5 + PP2 + MTP 必开改造方案

> 版本：1.2，2026-09-30；已落实自审后的设计修正。
>
> 正式目标：10 张 Tesla T10，TP5 × PP2，MTP 必须开启并实际执行，PLE 大表从 SSD 按需读取。
>
> 状态：1.2版保留为设计规格；截至2026-10-01已进入独立副本实现与实测。MTP k=1 + 8K 的 TP5×PP2 正式验收已通过；k=2/4/8、真正多请求流水线、统一预算和集成仍以 CURRENT_STATE.md、AGENT_HANDOFF.md 的未完成项为准。
>
> 本次授权：用户“批准立刻马上修正”，更新自审后的方案并保留修订前备份。
>
> 方案基线：fastllm 分支 feat/ssd-prefix-cache，源码 HEAD bb1d41f5149f3e772ddd1c2b06ad7b942e144114。
>
> 旧版备份：TP5_PP2_QWEN38_FLASH_NEXT_PLAN.md.bak-before-mtp-required-20260930；SHA256 cf0f63a4c1b6257873596910ea871c4283dc95f4903d707483eed8e900ff8b30。旧版中的 MTP 关闭配置已被本文取代。

## 0. 本次修正与实施入口

本版将自审问题落实到接口、数据结构和测试门槛。下文是1.2版设计要求，实施记录见 CURRENT_STATE.md；2026-10-01的真实试跑完成十卡加载与一次目标接力，但 MTP 预热准入失败，未到8K/API验收。“设计修正”与“代码存在”均不等于部署通过。

| 自审项 | 1.2 版确定的做法 | 落实位置 |
|---|---|---|
| MTP 输入 embedding | 固定使用进程共享 BF16 CPU 表；显式 CPU 查行、FP32 小块上传，MTP 接收预计算 embedding | §4.2 |
| 默认采样与必开 MTP | 显式 greedy_strict 部署档；按最终有效配置在启动和请求准入时校验，不改原模型配置 | §5.1 |
| 两段检查点 | 明确全局层到本地槽位映射、消费位置与输出位置、两阶段提交协议 | §4.4、§5.2–5.3 |
| 双组执行和锁 | 每个 stage 独立 TP 状态、工作线程和执行锁；禁止跨阶段持锁等待 | §7.1–7.3 |
| 4 GiB 加载预算 | 在完整张量分配前新增区间读取接口；MTP 每组先按16个专家分块，统一预算 | §6.1 |
| SM75 BF16 MTP | BF16存储、FP32输入/累加的明确算子路径；多行MoE分为最多4行的小块，先做真实形状回归 | §6.4、§9.1 |

同时纠正自审中的两处过度表述：1.1版已经选择CPU共享embedding，缺少的是强制CPU查询和生命周期接口；forwardMutex 属于 ThreadTpState 对象，并非进程全局锁，需要隔离两个阶段的状态，不是简单删除锁。

1.1版备份：TP5_PP2_QWEN38_FLASH_NEXT_PLAN.md.bak-before-audit-fix-v12-20260930。
SHA256：c2afb45d068f681187bf857615226a770999a3b443c4d8ca8cbf561a7b843880。
原1.0版备份继续保留。

以下标记为“拟新增”的接口、类型及参数均需后续实现，不能当作当前已有功能。

## 1. 目标与交付边界

模型路径：/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4。

给小白的解释：把 48 层模型分成前后两段，每段由五张卡共同计算；后五张卡还运行模型自带的 MTP 草稿网络。草稿先猜接下来几个 token（模型使用的文字单元），再让完整目标模型验证，只有验证通过的结果才能交给用户。

正式交付必须同时满足：

1. TP5：每段五卡按明确的分工表切分权重、计算与缓存。
2. PP2：前后两段分别运行 24 层，并能够重叠处理不同请求的微批。
3. MTP 必开：启动时必须加载草稿权重；适用请求实际生成草稿并由完整目标网络验证。
4. PLE SSD：约 51.20 GB 的 PLE/N-gram 表留在原始 Safetensors 文件，按需读取行。
5. 不允许启动参数写了 MTP、执行时却静默降级为普通解码。
6. 正确性、峰值内存、取消/拒绝回退、实际加载的新库均有独立验收证据。

中间步骤可以先做“前后两段串行接力”来排查正确性，但它只是调试版本，不能标为真正 PP 流水线已完成。MTP 关闭的运行只允许出现在隔离的测试对照中，不属于正式配置。

正式部署是一个对外服务，内部包含两个五卡工作组；不采用两个独立 API 服务来拼接。

~~~text
输入 → Stage 0：GPU 0–4，目标层 0–23
     → 四路残差状态交接
     → Stage 1：GPU 5–9，目标层 24–47、最终输出头
     → Stage 1 的 TP5 MTP 草稿网络产生候选
     → 候选 token 返回 Stage 0，由两个目标 stage 验证
     → 同步提交已接受前缀、撤销未接受后缀
     → 发布已验证的输出
~~~

单条回答仍有“下一个词依赖上一个词”的因果关系。PP 重叠主要来自不同请求及可分块的输入；MTP 的速度取决于草稿接受率与验证成本，不能预先承诺单请求翻倍。

## 2. 已验证事实与尚未验证事项

### 2.1 硬件和拓扑

以下为本次调研的查询快照，实施前必须重新检查：

- 十张 Tesla T10，每张 16,384 MiB，计算能力 7.5（SM75），驱动 615.71.09。
- GPU 0–4 组内为 PIX；GPU 5–9 组内为 PIX；两组之间为 PHB。
- 查询时十张卡显存均为 0 MiB。
- NVML 的 P2P 读取能力查询为 OK；这不是实际传输速度或长期稳定性测试。
- CPU 为 E5-2696 v3，36 个逻辑线程、单 NUMA 节点。
- 查询时主机总内存 67,299,749,888 bytes，可用 64,686,387,200 bytes。

项目经验记录中有驱动故障及组 0 GPU 不可访问的历史记录。当前查询正常不能证明两组负载长期稳定；P0 必须先验收两组通信、跨组传输与驱动健康，失败时保留诊断，禁止自动重启主机或 GPU 来掩盖问题。

### 2.2 模型结构和 MTP

依据模型 config.json 和 206 个 Safetensors 分片的头部：

- 架构：Qwen4ExpForConditionalGeneration / qwen4_exp。
- 目标网络：48 层，36 层线性注意力、12 层普通全注意力。
- 每个 24 层阶段各有 18 层线性注意力、6 层普通全注意力。
- hidden_size=2560，hc_count=4，主干四路残差宽度为 10240。
- 普通注意力：24 个 Q 头，K、V 各 2 个头，head_dim=256。
- 线性注意力：Q、K 各 16 个头，V 为 48 个头，头维度为 128。
- 每个目标层有 512 个路由专家，每个 token 激活 10 个；专家中间宽度 640。
- 共享专家中间宽度也是 640。
- 词表 248,320，配置的最大上下文 262,144。
- MTP 配置只有一层 full_attention，包含 512 个 BF16 路由专家。
- MTP 没有主干的线性注意力层，不能把“线性 K=4/3/3/3/3、V=12/9/9/9/9”套到 MTP。
- PLE 权重实际位于全局层编号 1，即第二个 decoder 层，归 Stage 0。

### 2.3 精确权重统计

GB 按十进制计算；GiB 按 2 的 30 次方计算。文件大小包含头部，张量有效载荷不包含头部。

| 项目 | 字节数 | 说明 |
|---|---:|---|
| 路由专家文件，192 个 | 67,987,279,488 | 目标专家 NVFP4，含头部 |
| BF16 文件，4 个 | 16,007,756,462 | 包含主体、embedding、输出头、视觉、MTP |
| PLE FP8 文件，10 个 | 51,200,267,901 | 约 51.20 GB / 47.68 GiB，含头部 |
| 全部 206 个文件 | 135,195,303,851 | 约 135.20 GB，不能整体当作 GPU 常驻量 |
| 目标路由专家张量有效载荷 | 67,948,314,624 | 约 63.282 GiB，包含量化比例系数 |
| PLE 表有效载荷，128 个张量 | 51,200,245,760 | FP8 表；比例系数另有一个张量 |
| MTP 全部有效载荷，31 个张量 | 5,214,301,696 | 约 5.214 GB / 4.856 GiB，正式部署必须计入 |
| MTP packed 专家有效载荷 | 5,033,164,800 | BF16，包含下面两块大张量 |
| MTP 其他张量有效载荷 | 181,136,896 | 注意力、投影、归一化等 |

MTP 两块最大张量：

- gate_up_proj：BF16，形状 [512,1280,2560]，3,355,443,200 bytes。
- down_proj：BF16，形状 [512,2560,640]，1,677,721,600 bytes。

把 MTP 5.214 GB 除以 Stage 1 的五张卡，得到约 0.971 GiB/卡，仅是理想均分平均数。复制的投影/归一化、embedding 的布局、草稿输出头副本及工作区必须另外计账。

### 2.4 当前源码能做什么、不能做什么

| 位置 | 已核对行为 | 需要的改动 |
|---|---|---|
| [qwen4_exp.cpp:1542](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1542) | TP 要求头数整除 | 用逐 rank 的完整头范围与映射替换限制 |
| [qwen4_exp.cpp:1610](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1610) | 本地头数用整数除法 | 按分工表设置不同本地头数 |
| [qwen4_exp.cpp:1750](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1750) | KV 切片假设一致 | 支持中间 rank 持有两个 KV 头 |
| [qwen4_exp.cpp:1766](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1766) | 专家按 128 宽度分块 | 复用并用于目标专家及 MTP 专家 |
| [qwen4_exp.cpp:1560](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1560) | TP 延迟专家上 GPU | 加入有界按层加载、即时切分和释放 |
| [model.cpp:5513](/mnt/nvme/LLM/0925/fastllm/src/model.cpp:5513) | 已有加载分组回调 | 接入目标层分组与 MTP 分块读取 |
| [fastllm-multicuda.cu:2400](/mnt/nvme/LLM/0925/fastllm/src/devices/multicuda/fastllm-multicuda.cu:2400) | 创建新 TP 组会替换旧组 | 独立通信组对象、独立生命周期 |
| [fastllm-custom-allreduce.cu:2336](/mnt/nvme/LLM/0925/fastllm/src/devices/multicuda/fastllm-custom-allreduce.cu:2336) | 自定义归约只接受 2/4/6/8 卡 | TP5 使用普通 NCCL，避免套用特化内核 |
| [basellm.h:519](/mnt/nvme/LLM/0925/fastllm/include/models/basellm.h:519) | 已有模型专属调度器接口 | Qwen4 实现自己的 PP/MTP 调度器 |
| [qwen4_exp.cpp:2641](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:2641) | MTP packed 专家保留 BF16 | 流式切分，禁止继承目标 NVFP4 布局 |
| [qwen4_exp.cpp:6363](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:6363) | TP MTP 当前有采样/约束限制 | 正式模式明确验证条件，不能静默降级 |
| [qwen4_exp.cpp:7505](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:7505) | 已有 MTP 草稿计算 | 归 Stage 1 TP5，使用独立草稿状态 |
| [qwen4_exp.cpp:11072](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:11072) | 已有接受前缀和拒绝回退 | 扩展为两个目标 stage 的一致提交 |

模型 README 只声明其 Blackwell/SGLang 验证范围；FastLLM 文档中部分 FP8、视觉及 MTP 说明与当前源码有差异。本文以实际模型配置、张量头部和上述源码为静态证据，不把其他硬件/模型的结果当作本机验收。

尚未验证：实际 TP5 算子、两组持续通信、整模流式加载、MTP 接受率、正式 PP 重叠、长上下文、最终逐卡显存和性能。所有这些都属于后文实施门槛。

## 3. TP5 分工表及计算规则

以下 rank 是阶段内编号。Stage 0 对应 GPU 0–4，Stage 1 对应 GPU 5–9。

| Rank | 目标普通 Q 头 | 普通 K/V 头 ID | 目标线性 Q/K 头，各自 | 目标线性 V 头 | 每个专家中间宽度 |
|---:|---|---|---|---|---:|
| 0 | 0–4，共 5 | A | 0–3，共 4 | 0–11，共 12 | 128 |
| 1 | 5–9，共 5 | A | 4–6，共 3 | 12–20，共 9 | 128 |
| 2 | 10–13，共 4 | A、B | 7–9，共 3 | 21–29，共 9 | 128 |
| 3 | 14–18，共 5 | B | 10–12，共 3 | 30–38，共 9 | 128 |
| 4 | 19–23，共 5 | B | 13–15，共 3 | 39–47，共 9 | 128 |

普通注意力 Q0–Q11 对应 KV-A，Q12–Q23 对应 KV-B。Rank 2 的四个 Q 头必须按两对分别对应 A、B，不能使用“每张卡只取一个 KV 头”的旧公式。

MTP 只有普通全注意力：使用上表的普通 Q=5/5/4/5/5 和 KV=A/A/A+B/B/B；不使用线性 Q/K/V 三列。

权重、运行时参数和缓存形状必须来自同一个切分计划：

- Q 投影与对应门控行一起切，输出投影按同一全局头范围切。
- 线性注意力按完整 128 维头切分；一个 Q/K 头对应三个 V 头，不能各自独立均分。
- 每个专家的 640 中间宽度切成五块 128；gate、up、down 的范围一致。
- 目标专家保留 NVFP4 代码、FP8 分块比例系数和全局比例系数。
- MTP 专家源数据保留 BF16；SM75 计算沿兼容算子/明确的转换路径执行，不默认重新量化 MTP 专家。
- 主干共享专家和 MTP 共享专家分别按 128 中间宽度切分。
- 每张卡有全部 512 个专家的内部切片，不是把专家数量分成五组。
- hidden_size=2560 并不表示把每次主干残差缩为 512；层间仍保留完整的四路 10240 宽度状态。
- 两个 stage 的所有层继续使用原始全局层号，避免 RoPE、PLE、QSA、MTP 状态槽位发生编号错位。

MTP 不是“一层内部有八个头”：模型有一层草稿网络，运行多次可以猜多个 token。草稿数量 k 与网络层数是两个概念。

## 4. PP2 的阶段归属与交接

### 4.1 Stage 0：GPU 0–4

- 目标层 0–23，18 层 GDN、6 层普通注意力。
- 目标输入 embedding；PLE 原始 SSD 文件句柄和比例系数。
- 自己层的目标 KV、GDN、QSA，以及 PLE token/卷积历史。
- 如开放多模态，视觉编码和实际替代 embedding 在本阶段产生；视觉塔不强行套用 TP5 头数分工。

### 4.2 Stage 1：GPU 5–9

- 目标层24–47、最终超连接合并、归一化、目标输出头与唯一采样决策。
- MTP的31个源张量、512个BF16专家切片、草稿KV/QSA、四路hidden及候选列表。
- MTP使用目标网络的 model.language_model.embed_tokens.weight，再经 mtp.fc_embedding.weight 投影；它不是PLE表，也不计在MTP的5.214 GB源张量中。

**embedding路径固定如下，不再留三选一：**

1. PipelineRuntime持有唯一的SharedTokenEmbedding对象。CPU表保持BF16，形状[248320,2560]，原始载荷1,271,398,400 bytes（1.184082 GiB）。目标输入和MTP都通过它查行。
2. 拟新增 GatherTokenRows(token_ids, request_epoch) 接口。先验证token ID有限、为整数并处于词表范围，再调用现有CPU EmbeddingDirect取行。
3. 使用 Executor::RunOnDevice("cpu", "EmbeddingDirect", ...) 显式指定CPU；不能仅依赖当前普通Embedding的设备选择或lockInCPU标记。现有执行器只在部分CPU缓存配置下统一检查lockInCPU。
4. 每次调用创建独立的非持有Data视图，持有共享表的生存期引用；只共享不可变payload，不共享可能被Reshape修改的Data元数据。明确使用内存表路径，不启用该算子的文件低内存分支。
5. 将选中BF16行精确扩展为FP32，只转换小块；每行10,240 bytes，1024行10 MiB。用请求拥有的有界暂存槽上传至所在stage的leader，再广播到该TP5组。
6. 拟给目标阶段入口及RunMtpDraft增加precomputed_token_embeddings参数，形状[1,rows,2560]。PP模式要求使用此参数，跳过内部再次查询完整embedding表的语句。
7. 暂存槽在上传/广播完成事件确认后才能复用。取消请求也必须等待事件完成，不能提前释放CPU缓冲。
8. MTP先走host-chain；现有设备链要求GPU embedding，因此不直接复用整表驻GPU的条件。设备链优化另行验收。

复用证据：[CPU EmbeddingDirect](/mnt/nvme/LLM/0925/fastllm/src/devices/cpu/cpudevice.cpp:5733)、[显式后端调度](/mnt/nvme/LLM/0925/fastllm/src/executor.cpp:405)、[MTP原始embedding调用](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:7610)。

验收：CPU行与原始表对应字节一致；转换后与现有embedding结果一致；两stage并发查行无元数据竞争；Stage 1不出现五份完整embedding；取消后缓冲无越界复用。

### 4.3 边界数据

Stage 0 在第 23 层完成该层的超连接合并后，发送完整四路残差状态。Stage 1 从第 24 层继续计算：

- 第一段边界不得提前执行第二段的注意力归一化，也不得执行整个模型的最终输出合并。
- 已合成的四路残差足以作为目标主干交接；不额外传一套冗余 block output/injection 张量。特殊验证捕获数据按需要另设字段。
- 隐藏状态按真实 dtype 传递，不为减少字节数默改精度。
- 位置信息、请求编号、请求换代号、步骤/候选编号、实际长度、终止/异常信息跟随数据。

四路残差的核算结果：

| 输入块 | FP16 | FP32 |
|---|---:|---:|
| 单 token | 20,480 bytes | 40,960 bytes |
| 1024 token | 20 MiB | 40 MiB |
| 4096 token | 80 MiB | 160 MiB |

主干 residual 在现有路径可为 FP32，缓冲预算按实际执行形状测量。第一版使用两个有界交接槽位，生产者等 GPU 完成事件及接收确认后才复用槽位，禁止覆盖尚在使用的候选状态。

组间先传给接收阶段的 leader，再在接收 TP5 组内广播。数据 P2P 与 TP AllReduce 使用不同通信上下文。P2P 不可用时的主机中转路径必须预先定义并单独验收，不能运行中静默换传输策略。

### 4.4 全局层与本地缓存映射（拟新增）

~~~text
StageLayout {
  stage_id, global_begin, global_end_exclusive;
  target_layer_ids;               // stage0=0..23，stage1=24..47
  global_to_local;                // local=global-global_begin
  first_full_attention_global;    // stage0=3，stage1=27
  owns_ple;                      // 仅stage0
  owns_mtp;                      // 仅stage1
}
StageRequestState {
  request_id, generation, stage_id, layout_hash;
  target_cache[5][24];            // rank × 本地目标层
  request_runtime[5];             // GDN/QSA/PLE等，按所有权使用
  target_consumed_length, committed_step;
}
PipelineRequestState {
  StageRequestState stages[2];
  MtpRuntimeState stage1_draft;
  pending_anchor, verified_output_queue, next_step_id;
}
~~~

所有权重名称与层类型判断使用原始全局层号；缓存数组只接受经过映射的本地槽位。LookupTargetCache(global_layer) 必须检查该层属于当前stage。Stage 1的首个普通注意力是全局27层、本地3号槽位，不能访问不属于它的全局3层。

保持global_target_layer_count=48与local_layer_count=24两个独立字段，不把block_cnt从48直接改成24来伪装阶段模型。MTP缓存使用单独命名空间，不能与目标层索引混用。

逐一改造PrepareWeights、阶段Forward、CaptureTargetRuntimeCheckpoint、CommitTargetVerificationPrefix、ReserveServingCache、请求初始化/清理及prefix恢复中的全层遍历。旧代码还通过kvCacheId读取提示长度：[qwen4_exp.cpp:10910](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:10910)。新路径用显式target_consumed_length及本stage的首个full-attention缓存交叉校验。

## 5. MTP 必开执行合同

### 5.1 启动和请求约束

正式配置必须mtp_required=true，草稿数k为1–8；以k=1作首轮整模验收，再验证2/4/8。正式模式不接受k=0。

模型原始generation_config.json为do_sample=true、temperature=1.0、top_k=20、top_p=0.95。原文件保持只读；不能把该默认采样直接带进当前TP MTP，也不能悄悄替用户改采样。

**第一版明确新增greedy_strict部署档：**

~~~text
sampling_mode = greedy_strict
effective_do_sample = false
temperature = 0
top_k = 1
top_p = 1
repeat_penalty = 1
mtp_required = true
~~~

这是服务部署档的显式覆盖，不是修改模型的generation_config.json。没有选择兼容部署档而有效配置仍为模型默认随机采样时，启动前给出MTP_REQUIRED_UNSUPPORTED_SAMPLING错误。请求未指定的参数继承部署档；显式指定不兼容参数的请求在分配缓存前报错，不静默强制改成贪婪。

校验分两层：

1. 加载前检查布局、源MTP张量清单及归一化后的服务配置。
2. 每请求准入再检查最终有效GenerationConfig、返回logits及工具约束标志；然后在真实runtime校验MTP准备状态和选中后端。

服务层do_sample与原生IsSimpleGreedy不是同一个字段；必须同时满足归一化后的greedy语义以及原生MTP能力检查，不能只看temperature=0或Python布尔值。[IsSimpleGreedy](/mnt/nvme/LLM/0925/fastllm/include/fastllm.h:192)。

源张量缺失/形状错误、SM75路径未通过、预算不足或状态版本不一致均明确失败。当前ForwardBatch中转向普通ForwardTarget的分支，在required模式下必须区分合法目标预填/验证与“禁用MTP后的普通解码”；后者不得执行。

在KV自动预算前准备或预留草稿输出头副本、草稿KV与验证工作区。启动检查源张量31项；packed专家展开后运行时张量数会增加，不能错误要求内存weight_map仍只有31项。

随机采样、强制工具约束、返回logits与多模态按专项完成后开放；首轮greedy文本通过不代表这些能力已交付。用户将来要求保留模型默认随机采样时，必须完成TP5的概率分布汇总和拒绝采样路径，不能使用普通解码代替MTP。

统一错误至少区分：不支持配置、缺失权重、能力不足、预算不足、状态不一致、通信失败。每个错误带request_id、step_id和stage；不得通过关闭MTP重试。

### 5.2 一轮草稿与两段验证

~~~text
目标网络处理prompt/已确认输入
→ Stage 1保留目标四路hidden，并输出尚待目标消费的anchor
→ MTP把目标hidden与右移一位的token embedding配对，生成k个候选
→ [anchor]+候选返回Stage 0
→ 两个目标stage顺序验证
→ Stage 1作唯一接受决策
→ 两stage完成同一检查点提交
→ 对外发布已验证输出，继续下一轮
~~~

**输入消费位置与输出位置严格分开。** 设本轮前目标已消费N个token，候选输入为[anchor,d1,...,dk]，接受a个草稿：

- committedInputs=a+1，是anchor及a个已接受草稿组成的输入前缀长度。
- 两个目标stage的消费长度均变为N+a+1。
- 对外新增输出为[d1,...,da,z]；z是目标补正token，全接受时则为bonus token。
- z尚未被目标模型作为输入处理，保存为下一轮pending_anchor，不能提前写进目标KV、PLE或GDN状态。
- MTP可用目标hidden和右移后的[d1,...,da,z]继续产生下一轮草稿；其草稿长度按配对语义管理，不能靠猜测让所有数组长度相同。

例如N=100、k=4：a=0时目标消费长度101，只提交anchor输入；a=2时长度103，提交[anchor,d1,d2]；a=4时长度105，提交整个候选输入。三种情况z均留待下一轮目标消费。此例已用计算脚本核对。

预填的每一行hidden与“下一个token”的embedding配对。非末尾输入块的最后一行先存deferredTargetHidden/deferredPosition，收到下块首token后补齐配对。不得丢弃分块边界的这行，也不得用当前token替代下一个token。

验证已完成、但API尚未逐个发完的输出只从verified_output_queue取；不能每取一个已验证token又运行一次目标网络或再次推进缓存。

上述语义依据：[候选构造和提交](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:11037)、[预填右移配对](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:10900)。

### 5.3 双阶段检查点与部分拒绝

拟新增以下检查点，使用稳定request_id及generation，避免复用Data地址后把旧状态当新请求：

~~~text
PipelineCheckpoint {
  request_id, generation, step_id, layout_hash;
  base_target_consumed_length, pending_anchor;
  StageCheckpoint stages[2];
  DraftCheckpoint draft;
}
StageCheckpoint {
  stage_id, global_layer_ids, base_consumed_length;
  rank_snapshots[5];              // 24层的KV长度、线性状态和QSA状态
  ple_state;                     // 仅Stage 0所有者
  completion_events;
}
CommitDecision {
  request_id, generation, step_id;
  accepted_drafts, committed_input_count;
  target_consumed_length, correction_or_bonus_token;
}
~~~

目标普通KV使用已提交前缀长度及保留的前缀存储；线性recurrent/卷积状态、PLE历史以及QSA未满块/被覆盖边界需保存可恢复数据。不能只保存一个长度，也不应每轮盲目复制全部长上下文KV。

提交协议：

1. PREPARE：两个stage及草稿保存基线检查点，记录GPU完成事件。
2. VERIFY：两个目标stage执行相同候选版本。每个stage只更新自己的临时状态。
3. DECIDE：Stage 1 leader产生唯一CommitDecision，广播给两个TP组。
4. APPLY：两stage提交正确输入前缀、撤销未接受后缀；QSA跨界压缩块恢复或重建；草稿按配对位置恢复。
5. ACK：十个rank确认相同step和目标消费长度，并确认必要GPU工作完成。
6. PUBLISH：协调器才发布已验证输出，建立pending_anchor并允许该请求下一轮。

任何ACK缺失或版本/位置不同，不发布该轮输出。单进程发生不可恢复的CUDA/通信错误时请求失败，不能宣称能从坏掉的GPU状态继续运行。

两个stage相同的是目标消费位置与候选版本，不是所有物理数组长度：GDN为固定状态，QSA为压缩历史，MTP还包含右移配对状态。每类状态分别校验其不变量。

取消与迟到消息均携带generation；已取消请求的消息只用于释放资源，不能重新激活请求。buffer只有在引用归零且完成事件确认后回收。

### 5.4 性能优化和额外草稿头

当前 PrepareMtpDraftLmHeadWeight 会保留目标 lm_head，并可能新建 NVFP4 或 FP8 草稿副本。该副本并不包含在源文件的 MTP 5.214 GB 中。

- 先按照现有目标权重与草稿语义实现正确执行。
- 草稿输出头量化的格式、额外字节及首次创建时机必须记录。
- 目标输出头保持自己的验证权重，不能用低精度草稿头代替目标验证。
- k 的变化、CUDA Graph、设备 token 链、额外量化副本的开关都显式记录，不默改默认行为。
- CUDA Graph 放在基本 PP+MTP 验收之后；图成功捕获不能代替正确性或速度证据。

### 5.5 多模态、前缀缓存与采样兼容

当前 TP 对视觉替代 embedding 会标记 mtpDisabled，部分配置也会转到 ForwardTarget。正式模式必须查明并改造这些分支，而不是伪称 MTP 已开启：

- 多模态：Stage 0 产生的实际替代 embedding 和三轴位置必须与目标 hidden 对齐，按 MTP 的定义完成草稿初始化；验证其后文本生成确实使用 MTP。
- 前缀命中：缓存必须能恢复两个阶段及 MTP 的兼容状态；若缺少草稿状态，可以放弃本次命中并重算 prompt 来重建，不能关闭 MTP。
- TP/PP 分工、模型版本、dtype、草稿布局不同的快照不得混用。
- 随机采样/工具约束：当前 TP 限制没有完成扩展前，拒绝不支持的配置；完成后验收主模型与草稿在相同约束下的接受逻辑。
- 这些能力逐项开放和验收。未通过的模式明确报告，不能拿文本贪婪结果冒充全模式支持。

## 6. 流式加载与容量预算

### 6.1 主机加载峰值

仅目标专家有效载荷约63.282 GiB，不能规划为先在约62 GiB主机内存装满模型再切到GPU。4 GiB加载预算保留，但必须实现张量内部切片，不能只改变加载顺序。

**新增接口位置与合同：**

- 在src/model.cpp的SafeTensorItem增加ReadRawRange(relative_byte_offset, byte_count, destination, destination_capacity)。
- 验证偏移、长度、dtype对齐、加法溢出、tensor数据边界及文件实际长度；使用独立文件句柄/pread读满目标区间，短读、I/O错误直接返回失败。
- 在loadSafeTensorRange调用CreateBuffer之前检查Qwen4的StreamingTensorPlan。被该计划消费的MTP packed tensor不得再进入整张量CreateBuffer或旧的完整packed拆分回调。
- 元数据仍复用已有Safetensors解析器；这里只新增读取payload的分块路径。
- 保留未启用新并行模式时的旧加载行为，并做回归。

**MTP分块固定首版粒度：每组最多16个专家。**

每个专家的gate/up与down原始BF16载荷合计9,830,400 bytes；16个专家合计157,286,400 bytes（150 MiB）。按专家轴读完整连续行，再在CPU分成五份128宽度并上传。两块大张量均按相同expert ID配对，不必同时读取各自全部512个专家。

4 GiB预算覆盖所有活跃读取buffer、合并/转换buffer、TP切分buffer及尚未完成上传的固定页内存。已常驻的共享CPU embedding、索引元数据和服务控制结构单独列账，不藏进“加载预算”。

拟新增LoadBudget::Acquire/Release实行全局字节准入：先申请再分配，GPU上传完成事件后归还；不足则等已有块释放，不能一边占着整tensor一边等待下一块造成死锁。单块需求超上限时缩小专家块，不能扩大全局预算或整tensor重试。

目标NVFP4专家也按层和受预算限制的专家块处理，保留代码、分块scale、全局scale的关联。gate/up合并、重排和源内存释放必须有明确所有权。

验收使用真实MTP两块张量的首/中/末专家区间，与直接源字节对比；注入越界、截断、短读和上传失败；记录预算高水位、RSS、swap及GPU重排峰值。只有实测未超预算才宣称4 GiB保证成立。

已有加载分组回调是接入点，不是张量区间读取的现成实现。编译遵守SM75和-j30（用户 2026-10-21 更新）；加载并发由字节预算约束，两者不混用。

### 6.2 GPU 预算

准确预算应按每张 GPU 的实际布局计算：

~~~text
目标专家 + 所属目标层普通权重
+ 必要复制的归一化/超连接/输出权重
+ Stage 1 的 MTP 专家、投影、草稿头副本
+ 主模型 KV、MTP KV、GDN 和 PLE 状态
+ QSA 索引与预填工作区
+ PP/NCCL 缓冲、Marlin 重排峰值、CUDA 保留空间
~~~

可复核的下限是目标路由专家约 6.328 GiB/卡。旧版约 8.2 GiB/卡只是对普通权重布局的一阶估计，不是所有 rank 的精确占用，也未包含必开 MTP；正式可用容量必须重测。

MTP 专家按五卡切分，其他 MTP 张量未必均分；Stage 1 通常比 Stage 0 有更多固定占用。重点检查 Stage 1 rank 0 的不等宽线性层权重，以及 rank 2 的双 KV 头长上下文占用；实际最紧张的 rank 由逐卡账本决定，不能仅凭 KV 头数预先指定。

在当前 TP5 头计划、每段六层普通注意力、FP16 KV 下，只计算目标原始 K+V：

| 每请求上下文 | 单 KV 头 rank，每段 | 双 KV 头 rank，每段 |
|---|---:|---:|
| 32,768 token | 0.1875 GiB | 0.375 GiB |
| 65,536 token | 0.375 GiB | 0.75 GiB |
| 131,072 token | 0.75 GiB | 1.5 GiB |
| 262,144 token | 1.5 GiB | 3.0 GiB |

该表不包含 MTP KV、QSA、GDN、缓存增长富余、预填和验证工作区。不能据此宣布 262K 已可用，也不能只凭单卡 16 GiB 宣布它绝对不可用。

修改 ReserveServingCache 使其遍历本阶段实际拥有的目标层和 MTP 状态，按真实本地头数、验证候选长度及交接缓冲计算预算。全服务的请求/上下文容量取十张卡中最紧张者的结果，禁止 Stage 0 按自身余量独自接单。

首轮拟验收配置明确为 k=1、简单贪婪、context=4096、prefill chunk=1024、Graph 关闭。验证 k=2/4/8、chunk=4096、长上下文前重新测量工作区与 KV 容量；这些是拟测试档，不是已经生效的配置。

### 6.3 SSD PLE

使用现有 --ngram_device disk：直接读取原始 FP8 表行，并乘正确的 weight_scale；不能只将 FP8 字节转为高精度而漏掉比例系数。

SSD PLE 降低主机常驻内存。它与正在开发的 SSD 持久前缀缓存不是同一数据；本方案不改原始权重文件，也不依赖该缓存写核心重写来完成部署。

第一版目标专家和 MTP 专家均放 CUDA。当前 Qwen4 TP 对 disk 专家有独立限制，不能因为 PLE 支持 SSD 就宣称全部专家也支持该组合。

### 6.4 SM75的MTP BF16路径与前置测试

必须明确区分BF16源权重存储与GPU实际计算类型。首版MTP专家保持BF16存储，以FP32激活、FP32累加执行；不要求T10具备原生BF16 Tensor Core。

已查入口：[FastllmCudaFloat32MergeMOEBFloat16Indexed](/mnt/nvme/LLM/0925/fastllm/src/devices/cuda/linear/fastllm-linear-bf16.cu:365)。当前入口要求输入行数1–4、FP32输入、INT32专家索引、FP32路由权重，以及BF16专家权重。本方案的512专家、top-10、hidden=2560、intermediate=128符合其形状方向，但是否在目标SM75构建中正确运行仍需测试。

接入方式：

- MTP路由和共享专家照原有语义计算；路由专家输入显式适配为FP32。
- MTP预填/回放若超过4行，只把无状态的专家FFN计算按最多4行分块，保持原有行顺序、专家索引与score；不拆乱MTP注意力或KV时序。
- 每rank先完成自己的切片输出，再使用Stage 1 TP5归约；不能重新套用整模型十卡归约。
- capability检查失败时required模式报错，不降级成CPU专家或无MTP。现有函数名和源码分支存在不算测试通过。

P1必须新增真实形状单算子用例：本地gate/up=[256,2560]、down=[2560,128]、512专家、top-10，输入行数1/2/4及分块5/9/1024行。固定输入和专家选择，按相同BF16权重的CPU FP32参考比较。

验证dtype、输出形状、有限值、数值误差及并发组内一致性；检查SM75真实执行轨迹，记录二进制/库哈希。上述测试通过前，不进入整模PP+MTP试跑；如果数值门槛失败，修算子或适配，不通过放宽阈值交付。

## 7. 通信和调度设计

### 7.1 两组 TP 与阶段传输

两个阶段分别拥有ThreadTpState、工作线程、group context和执行互斥量：

~~~text
Stage0TpGroup：GPU 0..4
Stage1TpGroup：GPU 5..9，目标后段与MTP在此组内有序执行
StagePeer：leader之间的激活与控制消息
~~~

当前forwardMutex是ThreadTpState成员，不是进程全局锁。两个阶段若共用一个ThreadTpState会串行化；应各自创建独立对象，保留组内有序执行所需的锁，而不是直接删锁。[源码](/mnt/nvme/LLM/0925/fastllm/src/models/qwen4_exp.cpp:1419)。

NCCL方面仍须改造全局单组管理器。group context独立保存communicator、rank映射、generation、错误与提交屏障，旧接口保留默认组兼容；新stage调用必须显式绑定所属组。TP5首版固定普通NCCL，不进入2/4/6/8卡自定义归约或TP2特化。

锁与等待合同：

1. 一个设备使用固定rank worker和稳定stream。目标后段与MTP在Stage 1组内按任务顺序执行。
2. stage执行锁只覆盖本组任务；不能持有它等待另一个stage的结果或空闲交接槽。
3. 队列锁只负责出入队，取出任务即释放；不能持锁等待CUDA事件、NCCL或I/O。
4. 先获得输出槽位信用，再入队执行；交接消息携带完成事件，接收/广播完成后归还槽位。
5. 每请求step提交状态由协调器更新，更新后释放控制锁再通知workers。
6. 初始化、析构和权重清理只能在相关workers排空后进行；不在Stage 0仍运行时执行会替换/清理其group的旧初始化代码。
7. 每组使用自己的线程执行器；共享allocator/临时空间按device和完成事件管理，禁止另一stage运行时无条件全局清理。

首版传输模式显式配置为cuda_peer，启动先验证方向、设备能力和样本校验。能力不足即启动失败，不偷偷改为host中转；若后续增加pinned_host模式，必须单独选择、预算和验收。同步提交的控制队列与数据槽位分开，避免队列填满时COMMIT/CANCEL消息无法送达。

故障时先标记generation失效、停止新任务、唤醒所有CPU等待者，再终止/排空相关通信与GPU工作；不能持有队列/请求锁做通信器销毁。

### 7.2 真实流水线

复用UseModelSpecificScheduler/RunModelSpecificScheduler，建立两个stage的有界队列和一个请求协调器。一个微批是一个请求的输入块或候选验证块；算子batch仍为1。

拟任务状态机为QUEUED → TARGET_STAGE0 → TARGET_STAGE1 → VERIFY_DECISION → COMMIT_ACK → OUTPUT_READY；草稿任务DRAFT只在Stage 1运行，结束后向Stage 0提交带版本的候选块。预填没有候选时使用同一阶段执行入口，但不伪造草稿次数。

初始交接槽位为2；并发请求数1/2/4/8分别验收并做总预算，不能认为两个槽位就能无条件容纳八个请求的KV。

当前NormalizeMaxBatchByModelCapability会在两个并发能力标志均为false时把maxBatch限制为1。[源码](/mnt/nvme/LLM/0925/fastllm/src/models/basellm.cpp:421)。新PP模式完成独立请求状态后设置并验证canDoConcurrentForward=true，canDoBatchForward仍为false；逐项检查启动warmup、准入和缓存预算处的maxBatch归一化。

Stage 0可处理请求B，Stage 1同时处理请求A的后段或草稿；同一请求在COMMIT_ACK前不能开始下一候选版本。交错输入块按请求自身顺序执行，并正确保留MTP的deferred prompt hidden。

以两个阶段的GPU时间线重叠及request/step标签证明真实流水线；只增加队列或吞吐变化不能作为证据。

### 7.3 取消、异常和生命周期

取消标记带 request_id、generation 和候选版本。两阶段停掉该请求的后续排队任务，等待已提交 GPU 工作完成，再回收请求状态和交接缓冲；其他请求的状态保持独立。

任何候选状态校验失败都不发布未验证输出。通信错误可影响整组时，停止相关组并使请求明确失败；不自动改拓扑、改成无 MTP 模式或重启机器。

## 8. 实施步骤与文件位置

以下步骤均为待实施内容；此次批准只更新文档，不执行这些工程操作。

| 阶段 | 要做什么 | 进入下一阶段的条件 |
|---|---|---|
| P0 | 隔离worktree、版本/硬件快照、冻结接口及单组基础探针 | 基础环境明确；双组并存验收归P3，不把尚未实现的能力当P0前提 |
| P1 | TP5头映射、CPU行查表、阶段映射和SM75 BF16真实形状小算子，先测试 | 范围重组正确、host-row路径和BF16计算通过 |
| P2 | 新增分配前ReadRawRange及消费分支，按stage有界加载全部MTP | 4 GiB统一预算实测受控，没有完整packed分配后再切片 |
| P3 | 多通信上下文与有界阶段交接 | 两个 TP5 组同时存活，互不销毁 |
| P4 | 两段目标串行接力及 Stage 1 MTP 草稿，先 k=1 | 有实际草稿和完整 48 层验证 |
| P5 | 全/部分/零接受的一致提交、取消和恢复，k=2/4/8 | 两阶段及草稿的提交位置一致 |
| P6 | 模型专属 PP+MTP 调度器，真实流水线重叠 | 并发请求不串状态，实测有阶段重叠 |
| P7 | 多模态、前缀缓存、采样/约束的必开兼容逐项验收 | 每个开放模式实际执行 MTP |
| P8 | 显存/长上下文、性能、可选 Graph 和设备链、交接交付 | 完成矩阵，限制如实报告，没有静默降级 |

主要修改位置：

- src/models/qwen4_exp.cpp、include/models/qwen4_exp.h：头范围、stage 所属层、MTP 归属、目标检查点、启动缓存预算与专属调度器。
- src/model.cpp、必要时include/models/basellm.h：新增完整分配前的StreamingTensorPlan/ReadRawRange，接入已有分组/消费回调；CPU共享embedding持有者、4 GiB预算和MTP专家分块。
- src/devices/multicuda/fastllm-multicuda.cu、include/devices/multicuda/fastllm-multicuda.cuh：多通信上下文、生命周期及阶段传输。
- tools/fastllm_pytools/util.py、llm.py及服务端请求参数归一化入口：新PP布局、greedy_strict、MTP required的启动/请求双重校验及错误返回。
- test/basic、test/ops、test/api、test/benchmark 及 CMakeLists.txt：切片、双组、MTP 回退、流式加载、API 与真实样本验收。
- tools/qwen4_exp_reference_check.py 及必要的官方参考适配：现有参考主要处理 FP8 专家，须先补 NVFP4 E2M1、FP8 分块比例和全局比例解码，再用本模型作 oracle。

可按需要在现有模块旁新增 PP/MTP 状态与通信实现文件；不得把约束拆到未列出的目录或改动其他项目。

新增配置的拟合同：

~~~text
tp_size = 5
pp_size = 2
stage_devices = [[0,1,2,3,4], [5,6,7,8,9]]
stage_layer_ranges = [[0,24], [24,48]]
mtp_required = true
mtp_draft_count = 1    # 正式必须 >=1，验证后可选 2/4/8
sampling_mode = greedy_strict
mtp_embedding_mode = shared_cpu_rows
pp_transfer_mode = cuda_peer
host_load_budget_bytes = 4294967296
mtp_expert_read_block = 16
ngram_device = disk
target_experts_device = cuda
mtp_experts_device = cuda
~~~

--pp、--pp_devices、MTP required 等新入口尚不存在，不能把以上设计写成当前可运行的启动命令。旧 cudapp 只表示按层串行分配，不代表两个 TP5 组。

## 9. 验收矩阵

### 9.1 先写测试再实现

- 切分范围重组后与原权重逐字节一致；量化代码和比例系数配套。
- Q=5/5/4/5/5、双 KV 中间 rank、GDN Q/K=4/3/3/3/3 与 V=12/9/9/9/9 都有专门用例。
- MTP BF16 packed 专家不被主模型 NVFP4 配置改写。
- 两通信上下文的创建、销毁、失败、未完成操作持有均有用例。
- 23/24 层交接前后四路状态、位置和候选版本一致。
- 内存预算可追踪，超额准入有明确错误，不让未接受任务无界排队。

不能用陈旧二进制 PASS 充当结果。测试构建日志、源码基线和实际库哈希必须对应。

### 9.1.1 六项修正的专项验收

| 修正 | 必须观察的证据 |
|---|---|
| CPU embedding | 原始BF16字节与所选行一致；FP32结果正确；两组并发无元数据竞争；显存中无五份额外整表；H2D未完成时不可复用 |
| 采样校验 | 原始默认随机配置被清楚拒绝；显式greedy_strict通过；请求覆盖为top_k=20/约束/logits时在准入失败；不存在运行后静默降级 |
| 检查点 | 全局0/23/24/47及MTP命名空间边界；Stage 1首个普通注意力全局27；接受0/2/4时N=100分别提交101/103/105，z不提前写入目标缓存 |
| 锁与队列 | 两stage独立ThreadTpState；强制交错、满槽、取消、迟到ACK、通信错误下均能退出；不跨stage持锁等待；真正GPU重叠 |
| 区间读取 | 首/中/末专家、短读/越界/上传失败、预算不足；不得调用整tensor CreateBuffer后再宣称分块 |
| SM75 BF16 | 真实512专家与本地256×2560 / 2560×128形状，1/2/4行及多行分块，与独立参考比较 |

默认建议数值门槛：embedding/权重重组逐字节一致；BF16专家单算子按FP32参考采用atol=1e-3、rtol=1e-3，同时检查非有限值。该门槛是拟验收规则，不是已有测试结果；未达标先定位算法和精度差异，不事后放宽以伪造通过。

### 9.2 数值和真实样本

整模 TP1/纯五卡 CUDA 可能受容量限制，不能把它列为必定可跑的基线。先使用相同量化权重的逐层惰性参考及小尺寸算子，再比较可加载的串行多卡/已验证 TP 基线。

- 强制相同输入 token 作逐层 hidden/logit 对比，保留四路状态和最终输出头差异。
- 贪婪固定样本检查输出；跨 MTP 模式若有 token 差异，检查对应 logits、候选位置及浮点近似并列，不把随机分叉当作算法已正确或已错误。
- 同模式、同优化开关 A/B 单独要求确定性；未解决的数值偏差不能隐藏。
- 参考工具阈值需在相同 NVFP4 权重和运行时精度上校准、冻结；不能套用 FP8 报告或事后放宽通过线。

### 9.3 MTP 必开验收

对有足够正文生成长度的请求，必须同时提供：

- source_mtp_tensor_count=31，运行时展开的512专家及其他MTP张量覆盖完整；不能把源清单数和展开后的weight_map条目数混为一谈。
- requested_mtp 与 active_mtp，且 active_mtp>0。
- draft_rounds、proposed_tokens、verify_rounds、accepted_tokens、rejected_tokens。
- stage0_committed_position、stage1_committed_position、草稿提交位置/版本。
- 每轮草稿、完整目标验证和状态提交的事件记录；不能只数输出 token 或检查命令行。
- startup/post-warmup 的 MTP 权重、草稿头、草稿 KV、验证工作区账目。

必须覆盖 k=1/2/4/8，以及全部接受、部分接受、首个拒绝、EOS、输出长度边界、取消、错误后下一请求、两阶段顺序错位、压缩块边界和缓存恢复。

接受率可以为零，不能因此自动关闭 MTP。提前 EOS 或输出长度不足以开始草稿轮的终止要记录明确原因，不冒充普通解码回退。

### 9.4 真实流水线、API 和资源

- 并发 1/2/4/8 下固定相同样本，检查流式响应顺序、取消、状态隔离及对外错误。
- 验证 Stage 0/1 在不同请求上的真实 GPU 重叠，单纯吞吐变化不作为 PP 调度存在的证据。
- 本机网页端/API 实测文本；多模态和工具/采样模式按已开放范围分别验证。
- 长输入先 2K/8K/32K，再逐步 64K/128K/262144；每档 MTP 实际启用，并重新记录 KV/工作区。
- 冷/热 PLE 读取、RSS、固定页内存、swap、每卡显存及 SSD 抖动都采样。
- 性能 A/B 串行、顺序交错、至少三轮；固定输入/输出长度和草稿数，报告 TTFT、单请求速度、总吞吐和草稿接受率。
- 不预设 TP5+PP2+MTP 一定快于 TP8；速度未达目标仍如实报告，不关闭必需的 MTP。
- CI/CTest 或等价自动验证覆盖公共旧 TP 路径；缺 GPU 的 CI 不冒充本机通过。

## 10. 故障处理与回退

故障诊断首先保留错误输出、驱动状态、所有通信组和请求/候选版本。没有新诊断信息的重试不继续进行。

可回退的是代码版本、测试或优化开关，不是正式需求：

1. PP/MTP 验证失败时停止受影响请求；不能静默变成 TP5 单阶段或 MTP 关闭来交付。
2. 流水线重叠有问题，可以在独立调试中切回串行接力定位；该版本仍是未完成的 PP 交付。
3. Graph/设备链/草稿头优化失败，回到经过验证的同一 TP5+PP2+MTP 基本路径，明确记录优化开关变化。
4. PLE 性能不足时单独分析 I/O；不自动把 47.68 GiB 表搬入只有约 62 GiB 的主机内存。
5. 编译产物使用独立目录与库版本，回到保存好的旧库/源码版本前需相应执行授权，保留完整提交哈希和库哈希。
6. 文档回退使用1.1版备份TP5_PP2_QWEN38_FLASH_NEXT_PLAN.md.bak-before-audit-fix-v12-20260930，哈希见§0；原1.0版另存。未提交文档不能仅靠Git HEAD恢复，SHA256本身也不是备份内容。
7. 恢复后重新检查实际加载库、分支/HEAD、工作区和关键配置；不得重写提交历史或删模型/缓存数据。

## 11. 实际使用副本、构建与交接

调研时默认 ftllm 位于 /home/sy/miniconda3/envs/fastllm/bin/ftllm；它使用该环境 site-packages/ftllm 中的库。项目 build-fastllm/build-ssd 中的库与已安装包是不同副本，不能只改源码就声称用户已生效。

实施时先在项目目录内建立获授权的独立 worktree，例如 fastllm-tp5-pp2，基于记录的完整 HEAD；保留当前 SSD 工作树及用户文件。按已有 CMake 配置补充 SM75，并用 -j30 构建：

~~~text
cmake -DCMAKE_CUDA_ARCHITECTURES=75 ...
make -j30 fastllm_tools
~~~

以上为待实施示意，不能在没有完整 configure 参数和授权时直接执行。记录构建日志、各文件版本、测试可执行文件时间和新库 SHA256。

实际运行优先使用该独立构建目录的 ftllm Python 包及库，显式选择 Python 环境和模块路径；启动后核对包路径、/proc/<pid>/maps 中的真实库及其哈希。不要为验收覆盖系统安装包或线上库。

交付清单：

- 新 PP/MTP 布局、必开请求合同、全部参数默认值与显式变更。
- 可重放的配置/构建/启动步骤，真实样本、验收结果及日志路径。
- 完整源码版本、库哈希、十卡峰值账目、MTP 执行与 PP 重叠证据。
- 已支持和未支持的请求模式、容量、性能、风险及回退文件/版本。
- 原始权重路径及只读策略，独立 worktree/构建目录和后续接手入口。

此次1.2修订只更新方案并保存1.1原文备份；原1.0备份保留。源码、权重、进程、构建库和Git历史不涉及。设计修正已落盘，工程实现与GPU验收尚未执行。
