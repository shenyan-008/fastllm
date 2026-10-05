# 加载提速阶段调研报告（2026-10-05）

## 结论先行

当前已验证最快版本仍是 arena16：`startup.ready=235884 ms`，`load=223636 ms`，库 SHA256 前 16 位 `c9ec33ddec57b916`。这份报告没有改引擎、没有编译、没有启动 GPU，也没有把未经本机实测的业界数字当成收益。

本轮最小候选应先放在**权重合并规则的按输入名索引**，而不是再次做整文件/大窗口预读：

1. 先在 `src/model.cpp:5470` 的规则扫描外加默认关闭的计数，确认扫描次数是否解释 `load_other=45.1 s` 和线程墙钟损失；这一步只增加观测，不改变语义。
2. 如果计数证实扫描很大，再建立 `weightName -> 按原 vector 顺序排列的规则编号` 精确索引，只访问当前完整输入名可能命中的规则；未知输入名可安全得到空候选，因为旧循环对它也不会命中任何 `allInputs`。只有索引不可用或规则在索引建立后动态变化时才走原全扫描回退。索引应使用指向现有规则字符串的 `string_view`，避免复制约 25k 条规则字符串，先测 RSS。
3. 通过离线等价性检查后才编译和实测；只有 ready 低于 235884 ms 且功能、预算、显存门禁全部通过，才允许替换最佳版本。

读盘/上传重叠仍是后续方向，但当前数据不足以证明它是首要收益点。此前“64 MiB 大块顺序预读”真实 TP5 部署负优化，已经回退，不能重做同一方案。

## 本机已查证的基线与约束

权威日志：`evidence/pp2-load-speedup-20261002/snake/arena/server.log:357-393`。

- ready：`235884 ms`；load：`223636 ms`。
- `buffer_total=108362860 us`，其中 `file_io=97513649 us`、`compact_read=86251469 us`。
- `upload=66141454 us`，`upload_split=50325375 us`，`upload_repack=7731180 us`。
- `load_other=45134686 us`。
- `worker_sum=1764030306 us`，16 个线程归一化后约为 `0.493` 个墙钟倍数（算式：1764030306 ÷ (16 × 223636000)）；这只说明存在明显串行/等待或未计时工作，不说明某一个具体函数就是根因。
- 主机预算峰值 `1481068544 B`，硬上限仍为 4 GiB；本轮任何候选不得增加该峰值。
- `repack: builds=240 experts=122880 stage_builds=0`；主机 staging 分支未命中，不能围绕“消除 staging”继续猜测。
- compact NVFP4 仍须满足 `cudaData!=nullptr && directMemory && !cudaDataBorrowed`；本轮不改变该上游前置条件。

本机代码路径：

- `src/model.cpp:4979-5075` 把张量分成 serial/parallel 两组，最多 16 个 worker，并在分配源缓冲前通过 `StreamingLoadBudget` 控制在途原始数据。
- `src/model.cpp:5470-5513` 对每个完成的 `weightName` 线性遍历 `model->weightMergeRules`，先用 `rule.allInputs.find(weightName)`，再检查所有输入是否完成和量化/形状条件。
- `src/models/qwen4_exp.cpp:3544-3570` 为每层建立 1 条 shared 规则和 `num_experts` 条专家 gate+up 合并规则；启用 MTP 时 `:3571-3588` 再建立一组 MTP 规则。按交接中的 48 层、512 专家、MTP=1 配置，规则数为 `(48×(1+512))+(1+512)=25137`，每条合并规则有两个输入名。这是由源码结构和当前配置计算出的规模，不是计时结果。
- `src/model.cpp:1233-1258` 的 compact E4M3 分支逐文件读取 weight 和 scale；`src/devices/multicuda/fastllm-multicuda.cu:1036-1120` 的 split 入口还会准备 root/peer 路径，不能把“读盘时间大”直接等同于“适合窗口预读”。

## 第一手来源一：NVIDIA CUDA Best Practices

- URL：<https://docs.nvidia.com/cuda/cuda-c-best-practices-guide/index.html>
- 抓取快照：`research/nvidia_best_practices.html`，文本证据：`research/nvidia_best_practices.txt`，SHA256：`34ba0a1fb3bb703e6aacfbc8cdd2e4f615e57f781f79aa133deb2e6970acdf3`。
- 原文（快照行 374）：传输有固定开销，“batching many small transfers into one larger transfer performs significantly better”，即可以把非连续区域先打包再一次传输。
- 原文（快照行 380、382）：pinned memory 带来高带宽，但过量使用会降低系统性能；`cudaMemcpyAsync` 要求 pinned host memory。
- 原文（快照行 389）：要让传输与计算重叠，设备必须支持并发 copy/compute，且使用不同的非默认 streams；应通过 `cudaDeviceProp.asyncEngineCount` 查证能力。

与本机的关系：这是“批量 H2D/异步流水线”的必要条件和边界，不是本机收益证据。当前 compact 源缓冲由普通 `new[]` 产生；只把现有同步 `cudaMemcpy` 换成 `cudaMemcpyAsync` 会违反 pinned 前提。T10/当前 CUDA 运行时的 `asyncEngineCount`、真正可用的 pinned 池上限、以及 split 内部 H2D 调用占比都尚未由本轮离线调研证明，不能直接改。

## 第一手来源二：vLLM 已合并的 O(1) 专家映射索引

- PR：<https://github.com/vllm-project/vllm/pull/58720>
- 合并提交：`ad6817b68d9b1d138eca2033cf90233bd0100bf3`（API 返回 `state=closed, merged=true`，合并时间 `2026-09-26T13:48:25Z`）。原始响应保存于 `research/vllm_pr58720.json`，SHA256：`1f07758af6101966284fd7cb563ffe336aee9e4c88b9fa6997052ca889584c69`。
- 实际源码快照：`research/vllm_routed_experts.py`，基于提交 `92044241a02f05de51420d654daf669de20b4691`，SHA256：`d6c91e39d3c1a2332f0eb3c5d0210d2859e94eb7aa57cfa04a6662607fcd923a`。
- 原文/实现（快照 `:42-61`）：`_index_expert_mapping` 按逻辑 expert ID 建索引，保留原条目顺序；遇到不安全命名返回空索引。
- 原文/实现（快照 `:918-931`）：对非 fused、且只有一个 `experts.` 的输入名取 expert ID，从索引取得候选；fused 或有歧义的输入继续全量候选。
- PR 描述给出的外部验证：在其 B300、Qwen3.6 NVFP4、warm-cache、TP=1 条件下，weight loading 中位数 `19.500 s → 12.819 s`，ready `38.977 s → 32.812 s`；这是 vLLM/B300 的外部数据，不能换算成本机收益。PR 同时报告参数/调用序列等价性测试；本机仍需自己的逐字节输出验收。

与本机的可迁移部分：`weightMergeRules` 也是按输入名决定候选规则，当前却在每个输入上从头扫完整 vector。可以复用“建立索引、保留顺序、遇到不安全情况回退”的语义；FastLLM 使用完整输入名，未知 key 可以直接为空候选，只有规则在索引建立后变化或索引不可用时才需要回退。

与本机的不同：vLLM 的 key 是 expert ID，FastLLM 的规则包含完整 safetensor 名字、量化/形状校验和并发锁；不能照抄 Python 实现，也不能跳过 `canMerge` 条件。建议使用现有规则字符串的 `std::string_view` 作为索引 key，并用规则编号保持 vector 顺序。

## 第一手来源三：fastsafetensors 的有界分块/流水线实现（作为边界参考）

- 仓库提交：`fc863ca224861e6f51b2e82b9898b5779c72abd8`，提交信息是“Add bounded-memory GDS loading with aligned chunk reads”。源码快照和来源清单见 `research/sources.json`；请求均通过显式 HTTP 代理 `192.168.3.247:42049` 完成。
- `research/fastsafetensors_nogds.py:109-195`：`set_chunk` 只选择一组 byte ranges；`submit_io` 为当前 chunk 分配紧凑 buffer，分块提交读请求；`wait_io` 等待全部请求完成后再暴露 tensor。
- `research/fastsafetensors_config.py:121-138`：流水线有 `queue_size`、`max_concurrent_producers`、`max_batch_bytes`、`device_memory_budget`；关闭流水线时显式 `queue_size=-1`，只保留一个 GPU batch。
- `research/fastsafetensors_gds.py:90-127`：chunk allocation 和固定设备开销被单独计算；GDS 路径还需要对齐和 cuFile/GDS 环境，失败时回退到 nogds。

与本机的关系：可借鉴“按 chunk 预算、显式 in-flight 数量、提交/等待分离”的结构；不能直接引入 GDS。当前项目是 C++/CUDA、SM75、10 卡 TP5×PP2，尚未有本机 cuFile/GDS 能力证据，且 compact 专家要求 directMemory。此前真实部署已经证明“整文件大窗口顺序预读”会从正常加载拖到 16 分钟级，因此本报告排除该实现方向。若以后做读/上传流水线，必须从单层、固定小窗口和现有 `StreamingLoadBudget` 的硬门开始，并先在离线真实分片上验证命中、并发请求数和预算。

## 一个必须避免的误导来源：vLLM PR #58791

- URL：<https://github.com/vllm-project/vllm/pull/58791>
- API 事实：本次抓取时 `state=open`、`merged=false`、`merged_at=null`，head `0fc0dc3c748d23f40e643794a614ff47d2d1fb20`；响应保存于 `research/vllm_pr58791.json`。
- 该 PR 的描述提出“bulk 3D loading”和“pinned host staging pool”，与本机碎片化 split 的症状相似，但它是未合并 PR，且硬件/框架路径不同。不能把它称为成熟已合并方案，也不能把描述里的 50+ GiB/s 或 <4 GiB/s 当成本机测量。

## 下一步最小候选：规则索引（先观测，后改）

### 需要先加入的默认关闭计数

在 `src/model.cpp:5470` 外层规则循环中记录：

- `merge_input_calls`：进入规则判断的权重输入数；
- `merge_rule_scan`：实际访问的完整规则条目数；
- `merge_index_candidates`：索引候选条目数；
- `merge_index_empty`：完整输入名不在索引中、返回空候选的次数；
- `merge_index_fallback`：索引不可用或规则动态变化而走全量扫描的次数；
- `merge_can_merge_pass/fail`：通过/拒绝量化形状条件的次数；
- `merge_output_count`：实际生成合并输出数。

计数必须默认关闭，只在 `FASTLLM_LOAD_TIMING=1` 输出。第一轮只插桩，不改变规则顺序、锁范围、权重合并和 CUDA 路由。若 `merge_rule_scan` 很小，立即放弃索引方向；若它占 `load_other` 的显著比例，再进入索引实现。

### 离线等价性检查（不占 GPU）

用真实 safetensors 名字和 Qwen4 当前规则生成两条候选序列：旧的完整扫描与新索引候选。索引 key 是完整的 `weightName`，不是从字符串中另解析 expert ID；逐输入比较 `(rule_index, input_name, output_name)` 序列，要求：

- mismatch=0；
- 完整输入名命中时，候选规则顺序与旧 vector 顺序相同；未知输入名得到空候选并与旧扫描的“无匹配”结果相同；只有检测到规则动态变化或索引不可用时才走原全扫描回退；
- `allFinishNames` 尚未满足时的延后合并行为完全相同；
- 规则索引只引用现有字符串，不复制 payload；记录新增索引常驻字节数和进程 `VmRSS`。

### 进入真实 A/B 前的门槛

- 只允许门禁脚本启动；先查 10 张卡显存、利用率和计算进程。
- A/B 固定同一个锁定命令、同一个 prompt、同一个库以外的环境；每一轮保存 ready/load、完整 timing 行、预算峰值、RSS/swap、库 SHA 和工作树快照。
- 只有候选 ready 严格低于 `235884 ms` 才进入可靠性验收；若不低于或失败，保留报告但不采用。
- 可靠性验收必须比较 `测试/prompt.txt`（按既有 GBK 解码规则）和贪吃蛇固定请求：输出逐字节一致、usage `17/512/529`、`finish_reason=length`、CUDA 错误为零；MTP 配置、启用状态和实际分支必须与基线一致。历史 arena 蛇请求的 MTP 事件为 0 只能作为该请求的基线对照，不能把“所有请求 MTP 事件必须为 0”当成门槛；长 prompt 另记录其正常 MTP 事件和输出可靠性。预算峰值不得超过 `1481068544 B`。

## 未采用/不建议事项

- **整文件或 64 MiB 窗口预读**：已有本机真实负优化证据，不能重试同一方案。
- **仅把 H2D 换成 `cudaMemcpyAsync`**：当前源是普通 pageable `new[]`，NVIDIA 文档明确要求 pinned memory；还需非默认 stream、事件和生命周期管理。
- **未合并的 vLLM #58791**：只能作为问题形态参考，不是成熟依据。
- **GDS/cuFile 直接移植**：当前没有本机 GDS 能力和收益证据，且会引入额外对齐、设备缓存和回退复杂度，不符合当前低显存最小候选。
- **擅自放宽 NVFP4 directMemory 约束或把源权重改成借用指针**：上游校验明确拒绝，不能做。

## 证据文件索引

`research/sources.json` 和 `research/sources-additional.json` 记录 URL、提交、文件大小及 SHA256；`research/vllm_pr58720.json`、`research/vllm_routed_experts.py`、`research/vllm_weight_utils.py`、`research/sglang_weight_utils.py`、`research/fastsafetensors_*.py`、`research/nvidia_best_practices.{html,txt}` 是本轮读取快照。除本报告及该 `research/` 子目录外，本轮未改动项目代码、脚本、模型、构建产物或其他记录。

## 第二任务：完整输入名合并索引的生命周期审计

本节为第二次只读审计；当前 arena16 真机加载期间只读源码，没有编译、启动 GPU 或运行 CPU 性能测试。代码行号基于 2026-10-05 本次读取的工作区（`model.cpp` 已有默认关闭的 merge/锁等待计时，不能把本节当成索引已实现或收益已测）。

### 当前 Qwen4 HF 路径的生命周期已核对

1. `src/model.cpp:4778` 在父模型上调用 `InitParams()`，随后 `:4787` 调用 `GetTensorMap()`，完成空权重准备，直到 `:4972` 才调用 `OnWeightsCreated(allWeightNames)`。
2. Qwen4 的 `weightMergeRules` 写入仅出现在 `src/models/qwen4_exp.cpp:3550`、`:3561`、`:3577`、`:3590`，四处都属于 `InitParams()`（函数 `:3339-3606`）。当前完整文件对该成员的第五处引用是 `:3778` 的只读遍历；未发现加载期 clear/erase/替换规则或规则字符串的代码。
3. `Qwen4ExpModel::OnWeightsCreated`（`:1759-1765`）只设流式标志并调用 TP rank 准备；其 `PrepareThreadTpRanks`（`:1979-2086`）在 `:2005` 新建独立 rank 模型，在 `:2012` 初始化该 rank 自己的规则，未改变 HF loader 所用父模型的 `weightMergeRules`。
4. `GetTensorMap`（`:3609-3707`）只创建张量映射并调整目标类型；`OnWeightLoaded`（`:3710-3853`）登记 `streamingTpNames`、检查 PLE、处理权重数据/源权重释放；`OnWeightLoadGroupStarted/Finished`（`:1790-1869`）处理组状态和上传/释放；均未修改父规则。`OnModelWeightsLoaded`（`:3855-3924`）合成 PLE 元数据并准备权重，不修改规则。
5. 所有加载线程在 `src/model.cpp:5699-5702`（serial 组）和 `:5717-5720`（parallel 组）已 join 后，函数才进入最终 group callback、`OnModelWeightsLoaded` 和返回；局部索引可以在整个 HF 加载函数结束时销毁。

因此，对**当前 Qwen4 HF 路径**，在 `OnWeightsCreated` 返回之后、创建 worker 之前建一次局部只读索引，其 key 引用 `model->weightMergeRules[i].allInputs` 内的 `std::string`，引用可维持到加载函数结束。权重源 buffer 的释放、`model->weight.weight.erase(input)` 和 `streamingTpNames.clear()` 不涉及 `allInputs` 的存储，不能把这几类生命周期混为一谈。

这项结论只覆盖已审计的当前路径，不宣称未来新增回调任意修改规则也安全。若未来在加载期间再次调用父模型 `InitParams`、追加/删除规则或替换 `allInputs`，必须重新审计；在 string_view 已可能失效后做 hash 查找再决定回退不能解决悬空引用。当前 Qwen4 路径没有这类动态修改，不需要加入 fused/专家 ID fallback 框架。

### 最小局部方案（此处仅是待实施文本）

需要显式 include `<string_view>`、`<unordered_map>`；当前构建 flags 为 C++17，支持这些标准类型。插入点是 `src/model.cpp:4972` 的 `OnWeightsCreated` 返回之后。

```cpp
const auto mergeRuleIndex = [&]() {
    std::unordered_map<std::string_view, std::vector<size_t>> index;
    size_t entries = 0;
    for (const auto &rule : model->weightMergeRules) entries += rule.allInputs.size();
    index.reserve(entries);
    for (size_t i = 0; i < model->weightMergeRules.size(); ++i) {
        for (const auto &input : model->weightMergeRules[i].allInputs) {
            index[std::string_view(input)].push_back(i);
        }
    }
    return index;
}();
```

消费者在当前 `src/model.cpp:5479` 外层循环处做一次 `mergeRuleIndex.find(std::string_view(weightName))`；未命中可直接使用空候选，命中则按 `it->second` 的规则编号访问 `model->weightMergeRules[ruleIndex]`，继续执行旧循环中 `needMerge=true` 后的原有代码。不能使用消费者局部 `weightName` 的字符串视图作为持久 key，也不要在 worker 中使用 `operator[]` 向索引插新条目；共享 `const` 索引仅做查找。

这只改变“先选出哪些规则”，保留旧的 `allFinishNames`/`allWeightNames` 检查、形状和量化条件、`rule.rules` 顺序、锁范围、`OnWeightLoaded` 以及 CUDA 移动条件。`needMerge` 仍表示“存在包含本输入的规则”，即使另一个输入尚未完成也置 true，不能误改成“本次实际合并成功”；否则 `!needMerge` 后的 CUDA 移动行为会变。

### 同一输入对应多规则及重复语义

`include/models/basellm.h:138-150` 将一个 `WeightMergeRule` 内所有子规则的 `inputs` 合入 `std::set<std::string> allInputs`；因此同一输入在同一条规则中重复出现，旧外层过滤也只访问该规则一次。建索引必须遍历 `allInputs`，不能遍历 `rule.rules[*].inputs` 后不去重，否则同一规则可能被错误执行多次。

不同规则使用相同 input 时，旧 vector 从索引 0 递增访问所有命中规则；上述实现也是外层规则编号递增 `push_back`，自然得到完全相同的候选序列。两个内容相同的规则也是两条不同规则，编号都保留；不能对候选规则内容去重、只留第一个命中，或根据 hash 容器的枚举顺序执行规则。

### 最小 CPU 等价性验证位点（尚未执行）

- 对实际构造出的父模型规则和真实 `tensorMap` 目标 weightName，比较旧完整扫描得到的编号向量与新索引向量，要求逐编号一致；这里只检查映射语义，不读取权重 payload，不运行 GPU。
- 专门覆盖“一个输入出现在两条规则”“规则内容相同但编号不同”“单条规则的多个子规则重复同一输入”“未知完整输入名”“候选尚缺一个输入”“候选已完成但量化/形状不兼容”这些边界。前几项检查候选序列；后几项确认原内层行为保持不变。
- `needMerge` 应与旧的“至少一条 rule.allInputs 含输入”结果一致，而不是与成功输出数量绑定；这项直接影响 `src/model.cpp:5656-5659` 的 special CUDA 移动分支。
- 只有 map/header 索引新增常驻内存，不能把原始权重 payload 纳入索引。报告构建前后 VmRSS 和索引条目/编号计数；使用 string_view 避免复制 key，但 hash 节点和每个编号 vector 仍有真实成本，不能凭“只几 MB”宣称内存门槛已过。
- 第一轮最小实现建议只覆盖本机实际走的 HF safetensors 分支；`src/model.cpp:4239` 的另一加载分支有独立规则扫描，未经本轮性能证据不一并扩大改动。

当前 `mergeProcessUs` 包裹完整规则处理（`:5477-5628`），内部还包括合并和回调及锁等待；其值是判断方向的线索，不能全部当成规则查找可省时间。收益仍需候选端到端 ready 与可靠性实测。
