# Qwen3.8-Flash-Next-NVFP4 预填充与持续输出调研

日期：2026-10-06。工作对象：`fastllm-tp5-pp2`，本地最新 HEAD `1c730158fe07a41f2b59ad6ca509bb8c19c7310b`。本调研未启动 GPU、未修改模型、未修改推理源码；仅新增本报告。后续基准以该 HEAD 和真实加载库为准，不能拿外部性能替代本机测量。

用户验收目标是 **预填充至少 2000 tokens/s、持续输出至少 100 tokens/s**。优先拓扑是物理 GPU0–4 中选四张、GPU5–9 中选四张，各组内部 TP4，再组成 PP2。报告不降低此目标；将“外部数字属于什么条件”与“本机缺少什么机制”分别列清。

## 可审查结论

1. **当前 PP2 的 target 图不能覆盖整个两阶段。** 既有 target 图代码按整个 48 层模型检查后续缓存，stage0 在 stage1 的空缓存处返回；stage1会将首QSA缓存ID改为27，因此能从第27层后进入已有backbone图。简单设置 `FASTLLM_CUDA_GRAPH=1` 可能加速stage1 target和MTP draft，仍不足以让stage0图重放；必须分阶段计数确认。
2. **当前 PP 的 TP all-reduce 直接调用 NCCL，绕过已有 custom all-reduce。** TP4 组能借鉴按组拥有的低延迟 collective；不能只开现有环境变量，现有 custom 状态是单例，push 又仅支持 TP2。
3. **SM75 的 GDN FP16/Triton prefill 是显式 opt-in，既有锁定部署未开启。** 关闭时 QKV、Q/K/V、beta/decay 走 FP32 与多段准备；这是一条可直接做单变量实验的路径，但会改变 prefill 中间激活精度，须质量核验，FP32 SSM 状态必须保持。
4. **TP4 并不自动等于 MoE 等分四份。** 当前 Marlin 要求 128 列对齐，640 宽专家在 TP4 中分成 256/128/128/128，重的 rank 按层轮换；TP5 恰好 128×5。TP4 的 attention/GDN 头分配更规则，而 MoE 层的最慢 rank 承担更宽专家，必须实测净收益。
5. **HC 大矩阵当前在每个 TP rank 全量复制并计算。** 成熟实现有 HC 分片、融合和通信链；这是输出速度的重要候选，先测实际时间，不能从权重字节数直接宣称收益。
6. **PLE 的本机 SSD 小行串行读取、CPU FP8 解码和就绪时机与 1Cat 的 pinned-UVA 并不相同。** 能借鉴异步预取、批量去重、页级合并与 bounded cache；本机约 62 GiB RAM 不宜直接照搬 47.68 GiB 全表 pinning。
7. 已找到同模型 V100 单请求 prefill 超过 2000 与部分自然输出超过 100 的真实公开记录；**它们是 V100-SXM2-32GB×4、TP4/PP1、图重放、MTP4、pinned PLE，与本机 T10×8/TP4×PP2 的硬件和状态不同。** 外部 MTP 输出速度随接受长度变化，固定 8K 请求仍有 55.79/约 71.4 tokens/s 的记录，不能把最高自然样本当所有场景保底。

## 外部来源：访问与版本状态

以下网页/API 于本轮实际访问。GitHub API 使用 GET，不需要凭据。本文中的性能均为来源报告，未在本机重放。`raw.githubusercontent.com` 对三份原始文件返回连接重置，改用 GitHub Contents API 成功获取；404 的 recipe Markdown 路径未当证据。

| 来源 | 本轮访问 | 已核实状态/用途 |
|---|---|---|
| [vLLM #53896](https://github.com/vllm-project/vllm/pull/53896)；[API](https://api.github.com/repos/vllm-project/vllm/pulls/53896) | HTTP 200 | 2026-08-31 已合并，`e126687a9a828d513c01a07cd69f025f27d63280`；模型支持；验证硬件 GB300、GB200、H200、MI355X。 |
| [vLLM #53899](https://github.com/vllm-project/vllm/pull/53899)；[API](https://api.github.com/repos/vllm-project/vllm/pulls/53899) | HTTP 200 | 已关闭，`merged_at=null`；CPU worker PLE offload，说明转向 UVA #54371。不能仍称“最新未合并上游”。 |
| [vLLM #54371](https://github.com/vllm-project/vllm/pull/54371)；[API](https://api.github.com/repos/vllm-project/vllm/pulls/54371) | HTTP 200 | 2026-09-09 已合并，`3116c5d06bfe76501b3dd6b5434bfc7f3274f5e7`；UVA PLE 与 Engram TP。 |
| [vLLM #54517](https://github.com/vllm-project/vllm/pull/54517)；[API](https://api.github.com/repos/vllm-project/vllm/pulls/54517) | HTTP 200 | 2026-09-02 已合并，`f870b9297685bd3c968063b52b769315cb08fd7f`；PLE ID、gate、short-conv 融合与 key/value projection 合并。 |
| [vLLM #54129](https://github.com/vllm-project/vllm/pull/54129)；[API](https://api.github.com/repos/vllm-project/vllm/pulls/54129) | HTTP 200 | 已关闭未合并；disk mmap PLE；明确 V2 required、PP>1 unsupported。可借鉴机制，不能原样移植当前 PP2。 |
| [SGLang #36497](https://github.com/sgl-project/sglang/pull/36497)；[API](https://api.github.com/repos/sgl-project/sglang/pulls/36497) | HTTP 200 | 已关闭未合并；原介绍 PR 正文没有实测速率。不要从空速度模板推断性能。 |
| [vLLM 官方 recipe](https://recipes.vllm.ai/Qwen/Qwen3.8-Flash-Next) | HTTP 200 | 页面当前包含 H200/H100/GB200/GB300/MI355X 等部署建议与 H100 C64 总输出。页面说明模型尚不支持上游 PP。 |
| [1Cat Flash-Next NVFP4 文档](https://github.com/1CatAI/1Cat-vLLM/blob/main/docs/design/sm70_qwen38_flash_next_nvfp4.md)；[Contents API](https://api.github.com/repos/1CatAI/1Cat-vLLM/contents/docs/design/sm70_qwen38_flash_next_nvfp4.md) | HTTP 200 | 内容 blob SHA `837b9be057c337dc0d4a2599308aeecfdc7703bb`；包含同模型、V100 的速度和质量口径。 |
| [1Cat MTP4 默认 profile](https://github.com/1CatAI/1Cat-vLLM/blob/main/docs/design/sm70_flash_next_mtp4_default_profile.md)；[Contents API](https://api.github.com/repos/1CatAI/1Cat-vLLM/contents/docs/design/sm70_flash_next_mtp4_default_profile.md) | HTTP 200 | 公共当前 blob SHA `2d2812fc6a7cd4f5db3d2b990f03dc6e7cfeb851` 比本地快照有新增文字；下文标出的本地行号只对应本地文件。 |
| [SGLang 性能配置](https://github.com/sgl-project/sglang/blob/main/docs/src/snippets/configs/Qwen/qwen3.8-flash-next-benchmarks.jsx)；[Contents API](https://api.github.com/repos/sgl-project/sglang/contents/docs/src/snippets/configs/Qwen/qwen3.8-flash-next-benchmarks.jsx) | HTTP 200 | blob SHA `53e6a47370331b6ccd3f6849f9fc5e6c638e8fb3`；随机 1024/256、并发和 TPOT/输入加输出总吞吐口径。 |
| [Qwen 官方 README](https://github.com/QwenLM/Qwen3.8-Flash-Next/blob/main/README.md)；[Contents API](https://api.github.com/repos/QwenLM/Qwen3.8-Flash-Next/contents/README.md) | HTTP 200 | blob SHA `ac30ee1326238cc88d8bea22cc2c776e9f431647`；本次抓取未看到可用于证明 T10 2000/100 的性能表。 |

## 外部速度：不要混用口径

| 来源/记录 | 模型、硬件、拓扑 | 输入/输出、并发、MTP、图/PLE | 来源报告的数字 | 实际含义/限制 |
|---|---|---|---|---|
| 1Cat 默认 MTP4 固定请求，本地 `../1Cat-vLLM/docs/design/sm70_flash_next_mtp4_default_profile.md:29–40,62–73` | RadixArk Flash-Next NVFP4，4×V100-SXM2-32GB，TP4/PP1 | 8192/513、C1、greedy、MTP4；V2 FULL_AND_PIECEWISE；FP16 act/KV、FP32 SSM；47.68 GiB pinned host PLE | prefill 2573.63 ms；decode 55.79 tok/s；27.3963 ms/轮、接受长度1.5284 | prefill 可计算约3183 tok/s；输出的低接受长度限制了吞吐；固定强制长度并非自然输出质量集。 |
| 同文档自然输出 `:65–67` | 同上 | 70/284、89/329、72/421；C1；MTP4；自然 EOS | 135.23、148.36、86.94 tok/s；接受长度3.8243、4.2308、2.4561 | 同样的轮成本，不同接受长度就能跨过或低于100。必须记录“每轮发出几 token”。 |
| 1Cat HumanEval8，本地 `sm70_qwen38_flash_next_nvfp4.md:629–659` | 同模型4×V100，TP4/PP1 | 8个greedy无thinking自然代码；MTP4/五行验证；FULL+PIECEWISE；在线QPN8关闭 | 150.17 weighted pure decode；4.8125 mean accepted length；95.3125% draft acceptance；8/8语义测试 | 高接受代码集，不能代替长随机/采样推理保底。 |
| 1Cat 64混合题，本地同文档 `:703–730,753–762` | 同模型4×V100，TP4/PP1 | C1 sequential；thinking xhigh、temp1/top_p.95/top_k20、4096 output ceiling、MTP4、图开启 | 82.132 weighted pure decode；2.671 mean accepted length；41.777% acceptance；40/48严格通过 | 文档明确“不满足100，不能和150.17 greedy HumanEval互换”。 |
| 1Cat 最新 batch GDN 本地 `sm70_flash_next_mtp4_batch_gdn.md:3–12,50–62` 及末尾 integration gate | 同模型、4×V100、TP4/PP1 | 固定8192/513、C1、MTP4，V2 full/piecewise，FP16 act/KV、FP32 SSM | 21.411234ms完整轮；固定约71.35/71.41 tok/s；target15.479071、draft4.664252、sample/state.784805、prep.586950ms | 完整轮仍不是target-only；接受长度固定约1.528。移植机制有价值，不等于T10已有这些数字。 |
| vLLM #54371 PLE-offload table | Qwen/Qwen3.8-Flash-Next-FP8；PR性能段未显式给 GPU 型号 | prefill 8K/C2；decode 1024out/C64/MTP3；synthetic random token input；TP4/DP1 | no-offload33544.13 prefill/2261.37 raw decode；offload33322.61/2245.84 | 总吞吐；不是 C1 输出速度。硬件栏缺失必须明说，不能自行填GB300。PR明确接受归一化后 offload差异约平。 |
| vLLM #54517 E2E | Qwen/Qwen3.8-Flash-Next；GB300 TP4；另有BF16/FP8质量表 | SPEED-Bench throughput_8k、input max8192、out1024、ignore_eos；MTP3；5 warmup；graph配置未在该E2E正文完整列出 | C1 P50 1/TPOT234.00→244.61tok/s，TTFT184.31→172.31ms；C16 97.39→100.18；C64 46.00→47.59 | 原模型/BF16或FP8路线，不是本文T10 NVFP4；4.53% E2E远低于个别kernel39.55×。 |
| vLLM recipe H100 | H100、plain TP4 + PLE CPU offload；官方FP8推荐配置 | random1024-in/256-out、C64；recipe建议MTP3 | 约1430总output tok/s | 大并发总吞吐，不证明单请求100。 |
| SGLang 2×DGX Spark NVFP4，`../sglang/docs/src/snippets/configs/Qwen/qwen3.8-flash-next-benchmarks.jsx:68–95` | 两节点、TP2、NVFP4；image593134d17a | random1024/256，C1/C16/C24；此条未完整列出MTP宽度/graph模式 | low-latency TPOT19.94/79.16/101.95ms；116/379/464 tok/s/GPU | TPOT是请求延迟；另一个tok/s/GPU字段不是纯decode。未给出字段不能脑补。 |
| SGLang RTX PRO6000 Blackwell，`同文件:189–220` | 1×RTX PRO6000 Blackwell96GB、TP1、NVFP4、source4ccff141db | random1024/256，C1/C16；MTP和图模式须另看生成配置，速度条目未全列 | low-latency TPOT6.0/19.14ms；778/3426tok/s/GPU | 注释:197–198明确tok/s=(input+output)；output单独约1/5。不能把778当decode。 |

换算由工具实际计算：`8192/2.57363 = 3183.052731`。外部记录没有找到与本机 T10、TP4×PP2、最新 fastllm HEAD、固定真实输入、冷/热PLE和完整512输出全部匹配的 2000/100 证据。用户目标继续有效，但本机可达性必须靠完整基准和瓶颈实测。

## 当前 fastllm 静态路径证据与实验顺序

以下路径相对于本报告所在仓库根，行号对应 HEAD `1c730158`。这些是源码查证的机制，**耗时占比还未在本轮实测**。

### A. CUDA Graph 与 PP2 的阶段边界

- `src/fastllm.cpp:378` 从 `FASTLLM_CUDA_GRAPH` 设置全局开关；`include/fastllm.h:47` 默认false。既有锁定命令 `evidence/pp2-deploy-locked/20261004-015233/locked-command.sh` 用 `rg 'cuda_graph|CUDA_GRAPH|FASTLLM_CUDA_GRAPH'` 无命中；CLI `tools/fastllm_pytools/util.py:645` 自动图要求MTP==0，`:319` 又要求NVIDIA compute capability>75，SM75/MTP1不自动开启；`:1657` 明确按env调用setter。这不能代替真实进程env核验。
- `src/models/qwen4_exp.cpp:12644–12646` 用 `!pipelineStage` 排除阶段前缀图。`:12674–12689` 完整 backbone 的前置入口是PLE层；`:12765–12775` 后置入口是rank模型`kvCacheId`。**`:2023–2026`实际把rank的kvCacheId改为该阶段首QSA，stage1为27**，所以stage1能在第27层后进入backbone图，不能以全模型首QSA3推断stage1无入口。
- `TryRunDecodeCudaGraphBackbone :9508–9524` 从起始层检查到 `block_cnt`，要求所有后续 GDN 缓存均在当前GPU存在；stage0仅持有0–23层，后24–47空缓存导致 return false。随后 `:9617` 等也按全模型循环。stage1从首QSA27后检查的28–47层属于它，存在适用机会；现有图不能直接在stage0截于24再输出hidden，stage1的24–27层也仍在已有图前执行。
- MTP draft 图另有 `:8737–8753` 条件；开启图仍可能改变draft。实验先记录target/draft各自capture/replay/failed/recapture计数，并以原始普通完整输出计时确定收益。
- 当前target MTP图仅准入candidate sequence<=indexerCompressRatio4（`:9441–9446`），MTP4会产生M5而超出图条件；增加草稿宽度时必须补图支持/质量验收。CLI `--low_gpu_mem`关闭CUDA embedding/GPU token handoff（`tools/fastllm_pytools/util.py:652–657`），device draft chain又要求CUDA token embedding（`qwen4_exp.cpp:11914–11918`）；MTP1仅单draft，多draft实验才有跨draft chain收益空间。
- **可实现方向**：图start/end分别取stageBegin/stageEnd；stage0终点生成稳定hidden而不是lm_head；stage1入口消费稳定hidden；GDN/QSA cache signature只覆盖本阶段；MTP部分接受commit保留独立回滚状态。图与collective需全rank一致，不能仅改循环终点就宣称安全。

### B. TP collective 与 host barrier

- `src/models/qwen4_exp.cpp:2394–2413` 每次all-reduce前后两个TP host barrier；`:2416–2423` AllTrue也两次barrier。48层attention+MoE有大量小消息，需要量 readiness wait 和真正通信 kernel 分开。
- `src/devices/multicuda/fastllm-multicuda.cu:3789–3801` PP group wrapper直接`ncclGroupStart → ncclAllReduce → ncclGroupEnd`；对比通用wrapper`:3514–3516` 才尝试`FastllmCudaCustomAllReduce`。PP开custom环境变量并不会自动走它。
- `src/devices/multicuda/fastllm-custom-allreduce.cu:2336–2359` custom状态单例绑定唯一devices；`:2343–2344`只支持2/4/6/8，TP5不支持；`:2429`push仅TP2。两个TP4 stage需要独立状态/注册/释放生命周期，不能轮流重置共享单例。
- 1Cat V100同形状25KiB、96次collective/replay：pull1.1326ms→push.3637ms（`../1Cat-vLLM/docs/design/sm70_qwen38_flash_next_nvfp4.md:619–622`）。它证明TP4低延迟设计值得做，不证明本机PEX同样有三倍。
- **实验**：nsys短诊断量NCCL all-reduce、barrier前rank就绪偏差、提交间空窗；同时记录普通完整请求。先用两PEX各TP4，再做组拥有的collective isolated A/B。顺序/FP32累加与FP16舍入必须与基线核验。

### C. GDN prefill FP32 fallback、prefill chunk 大小

- `src/models/qwen4_exp.cpp:6918–6928` CanUseTriton决定mixedGdnPrefill；未进入时QKV转FP32；`:7133–7138` Q/K/V/beta/decay转FP32；`:7188–7213` CumSum/decay/多个matmul/TransferAttn与H/O阶段。
- `src/devices/cuda/cudadevice.cpp:3083–3104` 必须chunkSize64、K/V128、chunks>=2，SM75还要求`FASTLLM_CUDA_TRITON=1`；注释明确它选择FP16中间激活，SM80+自动、SM75 opt-in。既有locked command未设TRITON（进程环境仍需核验）。
- **第一轮单变量**：保持TP4×PP2/MTP1/chunk128/输入/采样不变，明确开SM75 GDN Triton路径、核对真实kernel dispatch，预编译费用另计；必要时关闭其他无关Triton kernel选项以隔离机制。使用项目`fastllm-triton-ops`技能前先读对应SKILL。输出token、语义与FP32 SSM状态核验；不得把改变精度路径隐去。
- **第二轮单变量**：128→512/1024/2048（内存余量逐步门禁）。当前128 token/chunk使每个专家分到的平均路由行数小，重复整48层、CPU/rank同步、两stage交接多；大chunk有减少固定成本与权重重读的可能，须测低占用/真实8K输入与峰值临时buffer，不能假定越大越好。
- `src/devices/cuda/moe/fastllm-moe-vllm-marlin.cu:3306–3309` smallBatch依据`routes<=experts*16`（本模型top10、512experts），增chunk跨阈值后会变kernel档位；因此须记录实际dispatch，而不能只看chunk参数。
- T10不能直接调用1Cat V100 FlashQLA-SM70：`../1Cat-vLLM/vllm/model_executor/layers/mamba/gdn/qwen_gdn_linear_attn.py:1757–1764` 实际源码写明86016B shared memory超出Turing65536B；VLK变体虽能装下，但2048token/chunk以上比Triton/FLA慢。这不是本次T10 microbench，不拿源码注释冒称本机实测。

### D. TP4 专家宽度与 HC 冗余

- `include/models/qwen4_pipeline_layout.h:95–101` 对专家按128列块分配；640/128=5个块，TP4只能某rank2块、其余1块，按layer轮换。`src/models/qwen4_exp.cpp:2261–2277` loader照该计划执行。因此TP4的路由专家局部宽度是256/128/128/128，而1Cat参考TP4 width160属于不同kernel对齐契约。
- attention/GDN按完整head分；`include/models/qwen4_pipeline_layout.h:82–94` TP4下头分得更规则。两方向相反，TP4实际净收益必须用整请求比较。
- HC不匹配 `.linear_attn.` /`.self_attn.`/`.mlp.`分片判定，落到`src/models/qwen4_exp.cpp:2321–2337` 每rank复制完整权重。`HyperMixNormalized :4203–4263` 每rank做down/injection/up；`hcCount4, embed_dim2560, rank320` 的full矩阵工作没有TP sharding。
- 1Cat有checkpoint FP16 HC分片（`../1Cat-vLLM/vllm/models/qwen4_exp/nvidia/sm70_fp16_hc.py:415–473`），group-owned TP4 HC collective融合。现有FastLLM同类融合对SM75存在实现，可先测其kernel与矩阵时间，再决定共享输入fused TC、hidden sharding或分片通信链。
- `src/models/qwen4_exp.cpp:12364–12370` 小MTP verifier强制exact batch阈值；`src/devices/cuda/linear/fastllm-linear-fp16.cu:2019–2024` M<8 native row-GEMV，不自动Tensor Core batch GEMM。1Cat exact M5/M10 packed GDN batch减少约.814ms完整轮（文档`:128–139`）但新增.71GiB/rank权重（`:145–158`），T10 16GiB不能直接接受它的内存代价。可研究原layout TC batch以避免重复pack，并保留舍入/累加契约。

### E. PLE 与两阶段重叠

- `src/devices/disk/diskdevice.cpp:1131–1180` DiskEmbeddingOp逐行串行、同次调用局部unordered_map去重；`:1161`每独特row调用ReadDiskPartRange；`:320–324`用缓存fd上的同步pread。PLE在`src/models/qwen4_exp.cpp:4499–4512` CPU将FP8/BF16转float向量。decode pinned async staging只在`:4519–4545` TP rank0、sequence1、hostInputTokens存在时使用；其他prefill/小MTP多行仍pageable CPU Data。
- 成熟UVA实现是完整表local shard pinned RAM、side stream gather；官方#54371逐字说明“GPU reads required rows directly through UVA, using a dedicated CUDA stream”，与本机disk小row路径不同。
- **实验**：精确记录每请求unique n-gram rows、pread调用/字节、page-cache major faults、PLE CPU时间、H2D完成event；真实不同输入冷/热分别报告。尝试有界row/page cache与下一chunk早预取、多个行批量合并、FP8直接上传后GPU转换；索引可由已知prompt tokens提早算出，不必等第2层开始。不得丢失EOS历史/拒绝MTP候选回滚。
- #54129一组8×3090 TP2/PP4 external comment [5455491682](https://github.com/vllm-project/vllm/pull/54129#issuecomment-5455491682) HTTP200明确撤销此前+5%说法：resident ITL15ms、mmap28ms；后续[5469995621](https://github.com/vllm-project/vllm/pull/54129#issuecomment-5469995621) HTTP200补resident PIECEWISE19ms，证明graph与boundary都贡献。**不是SSD一慢就只剩IO，也不是图开关一个原因能解释全部。** 该环境不是本机，含32GiB KV tier pool。
- #54517的融合设计可用于PLE key/value合并、gate、short-conv；但FastLLM已有`Qwen4PLEGate/CausalConv`（`:4640,4659`），先查真实dispatch，不能把上游kernel倍率重复算作本机收益。
- PP串行事实：`src/models/qwen4_exp.cpp:2801–2805`注释/锁直接说明serial coordinator；`:2907–2972` stage0全部rank Run结束后才`:3011` stage1.Run。`:3071–3077` stage0→stage1单root P2P并同步，再`:3091–3098`广播。
- **方向**：对长prefill采用两个有依赖顺序的微批/双buffer，stage0处理chunk n+1时stage1处理chunk n，前提是两stage独立cache及PLE/GDN状态顺序严格一致。这能填充PP idle，但单请求decode必须依赖前输出，不能把prefill的重叠收益冒当每token decode收益。另评估stage1含MTP/LM head负载下24/24是否均衡。

### F. NVFP4 MoE：分组复用与融合

- 当前 `src/devices/cuda/moe/fastllm-moe-vllm-marlin.cu:3356–3365` 对<=9 token的verifier每route独立padded row，注释为了避atomic nondeterminism；同expert重复route不必然共享权重。`:3379–3423` W13→独立Swiglu→W2→独立weighted sum。
- 1Cat MTP5捕获50route/平均24.69–34.71独特expert（`../1Cat-vLLM/docs/design/sm70_flash_next_mtp4_batch_gdn.md:274–293`），grouped weight reuse完整算子53.875→40.650us等，并保留原split-K/FP16 rounding；`:249–254`明确不是五次M1代替M5。
- 1Cat prefill indexed-A W13和fused-SwiGLU源码在`../1Cat-vLLM/vllm/model_executor/layers/quantization/nvfp4_sm70_moe.py:1792–1809,1863–1930`：metadata-only permute、直接input_row_indices加载、W13 epilogue输出SwiGLU。FastLLM Marlin也indexed input，不能说“必须先做indexed-A”而漏掉既有实现；其尚独立activation/weighted reduction可评估fusion。
- **实验**：采真实route IDs观察expert复用率；固定同真实权重、缓存状态、M1/M2/M5分别完整算子A/B。grouping要保留固定每token top10归约顺序；单次热同expertmicrobench不能代表跨48层真实工作集。

## 插桩/基准的证据纪律

1. **必须同时测预填充、TTFT、持续512输出**，短和长prompt均完整输出；8192上下文限制下留输出预算（例prompt不超过7680），或者明确提高context且同时记录变更。输出1 token只能测首token，不能代表decode。
2. 保存HEAD/patch、libSHA/实际`/proc/PID/maps`、物理→逻辑CUDA映射、所有参数、prompt tokenIDs/hash、output tokenIDs/text、finish reason、资源状态和收尾。
3. 输出速度记录普通wall时间、首token后输出区间、steady tokens33–512等一致口径。MTP同时记录draft/accepted/verification轮数、位置接受率、接受长度；不要把accepted token数当emitted token数。
4. 冷/热SSD page cache、prefix cache、真实输入/重复文本分别标注；prefix hit速度不可算成计算预填充速度。不开prefix的热页缓存仍可能很快，不能混为“全冷”。
5. 诊断工具单独取数，先普通→诊断→普通校准观察开销。Nsight kernel service sums可重叠、含collective wait，不能相加冒充完整wall；不同rank最大阶段不能拼成不存在的一条关键路径。
6. **现有 `FASTLLM_QWEN4_PP_TIMING` 数字不能直接作瓶颈百分比。** `qwen4_exp.cpp:2968/3119` stage0/stage1按每rankfetch_add，输出rank耗时总和；`:2959`forward包整stage0 ForwardTarget；`:7252`target包RunMoE且嵌套forward，异步提交没有统一GPU fence；`:2772`host_moe_pct把二者相加存在重叠；`:4333`plecopy包整个RunPLE且不是exclusiveSSD；ple_rows只有定义`:1025`和Take`:2769`，没有增量代码，所以0不能证明零lookup。保留现有日志，但需新闭合event/时间区间按含义解释。
7. 优化采用普通完整请求更快、质量和稳定性通过的版本；开MTP宽度、激活/KV精度、采样、cache、chunk、context等参数变更都单独报告。目标2000/100不可用高并发总吞吐、V100或单个幸运接受prompt替代。

## 建议执行优先级

| 顺序 | 验证内容 | 能排除/定位的问题 |
|---|---|---|
| 1 | 最新HEAD、两PEX各TP4的完整prompt+512output基线，MTP1；参数冻结；同时普通计时与一次短诊断 | 获得有效本机起点，确认分阶段target graph状态、NCCL waits、HC/GDN/MoE成本、MTP接受与CPU间隙。 |
| 2 | SM75 GDN Triton预编译/单变量A/B；随后prefill chunk分档 | 快速确认FP32 fallback和chunk固定成本是否是prefill主因；质量/内存门槛与速度并列。 |
| 3 | stage范围target graph；独立draft图计数和稳定workspace | 减少decode host launch/分配间隙，恢复图内shared/routed branch overlap。 |
| 4 | 组拥有TP4 collective、HC分片/融合，先isolated对照再完整请求 | 消除PP路径绕过custom与HC冗余；分清barrier readiness和链路。 |
| 5 | 真实route专家分组/activation/reduce fusion；MTP1→多token另作完整对照 | 提高NVFP4和验证轮效率；以emitted输出和接受率判断，多MTP不一定快。 |
| 6 | 有界PLE预取/页批量/FP8 GPU解码；长prefill两stage微批重叠 | 同时处理真实输入冷读与PP idle；显式避免全表pin导致主机内存压力。 |

本调研未断言当前任何一个候选已把本机速度提高到目标；最终判定由本轮真实TP4×PP2完整测速与质量结果承担。
