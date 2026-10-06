# 加载提速实施方案（TP5×PP2 Qwen3.8-Flash-Next-NVFP4）

> 版本：v2，2026-10-02（**已按自审查修正**：降级推算数据、撤回收益承诺、新增步骤 0 前置确认、新增改动归属决策）
> 基线备份点：git `ec2aec8f`（分支 `feat/qwen38-tp5-pp2-mtp`）
> 进度：**步骤 0（0a 可行性 + 0b 磁盘复标定）已完成 ✅**；步骤 1 代码改动**待用户拍板第 8 节选项**
> 步骤 0 证据：`STEP1-CODE-INVENTORY.md`（盘点 + 0a 结论）、`0b-disk-baseline-20261002-1250.txt`

---

## 1. 问题陈述

部署一次（模型加载到可服务）需要约 **6.5 分钟**，其中权重加载串行段 **272.5 秒**。
目标：在不改变数值计算结果的前提下缩短该时间。

---

## 2. 实测现状（全部可复核）

| 项目 | 数值 | 测量方式 |
|---|---|---|
| 模型载荷 | **135.16 GB** / 206 个 safetensors / 296,475 张量 | 逐文件 header 精算 |
| 单层（4 专家分片） | 1.416 GB / 6,144 张量 | 同上 |
| 硬件顺序读能力 | **3.1 GB/s**（三次复测 3.0–3.1） | `dd if=<分片> of=/dev/null bs=8M iflag=direct` |
| 当前加载吞吐 | **0.49 GB/s** | 135.16 GB ÷ 272.5 s |
| 纯读盘下限 | **43.6 秒** | 135.16 GB ÷ 3.1 GB/s |
| 串行段实测（7 次） | **272.5 s**（265.5 / 271.9 / 272.7 / 273.3 / 274.96 / 277.3 / 281.1） | 库内秒表 + 服务遥测 |
| 运行离散度 | **±2.9%** | 上列 7 次 |
| 拆解：读盘等待 | 约 110.9 s（约 40.7%）— **推算，非干净测量** | 库内 `read=` ÷ 16 线程（见 §2.1） |
| 拆解：CPU 转换+上传 | 约 161.6 s（约 59.3%）— **由 272.5 − 110.9 推得** | 见 §2.1 |
| 每张量墙钟 | 772 微秒（纯 I/O 仅需 49 微秒） | 独立探针 + 总时长 |
| 文件内向后回退 | **147,457 次**（每专家文件 768 次） | 全量 offset 校验 |
| 文件切换 | **4,053 次**（理想 206） | index 顺序模拟 |
| **PLE 纯顺序段** | **47.68 GiB / 10.719 s = 4.78 GB/s** | 同机同盘对照（**含页缓存命中**，见 §2.1） |
| 页缓存驻留 | 全模 24.78%；专家族 34.86%；PLE 0.01% | `mincore` 实测 |
| 每层结构 | 读(16 线程并行) → join → 上传(按 rank 串行、阻塞 H2D) → 下一层 | 源码 `model.cpp:5595-5629`、`qwen4_exp.cpp:1796-1864` |

### 2.1 数据可靠性分级（自审后补充）

| 等级 | 数据 | 说明 |
|---|---|---|
| ✅ **硬实测** | 135.16 GB 载荷；3.1 GB/s 顺序读；串行段 272.5 s（7 次 ±2.9%）；147,457 次回退；4,053 次文件切换；页缓存驻留率；每层屏障结构 | 可直接采信 |
| ⚠️ **推算/半可靠** | **读盘 110.9 s 与 CPU+上传 161.6 s 的拆分** | 来源是**已回滚的计时补丁**，且当时读出过 `651%` 的错误比例；110.9 s 是把线程时间 ÷16 得到，属**推算**。子代理用**独立口径**（diskstats、库计时）得到同量级，但**不是同一次测量**。→ 只能当作量级参考 |
| ⚠️ **有前提** | PLE 段 4.78 GB/s | **含页缓存命中**（PLE 文件读前驻留率 0.01%，但该段 47.68 GiB 不可能全从冷盘达到 4.78 GB/s）。只能证明"**该读法**可达此速度"，**不能证明冷盘顺序读亦然** |
| ⚠️ **口径分歧** | 3.1 GB/s | 我三次复测 3.0–3.1；子代理一次测到 1.5（很可能落在外部任务占用磁盘的时段）。以复测为准，但**建议动手前在磁盘空闲窗口再标定一次** |

---

## 3. 根因（三条，均有证据）

1. **读法太碎**：每个张量 `fopen+fseek+fread+fclose`；index 顺序在文件内**反复回退**（147,457 次，回退常达 64 MiB 以上），**打断硬件预读**，磁盘周期性完全空转。
   证据：PLE 纯顺序段同盘可达 **4.78 GB/s**，是平均值的 10 倍（**该段含页缓存命中，见 §2.1**，故它证明的是"该读法快"，不是"冷盘也这么快"）。
2. **逐层屏障**：第 N 层上传与第 N+1 层读盘**完全不重叠**；上传是阻塞式 `cudaMemcpy`（`fastllm-cuda.cu:6007`，且 `DeviceSync()` 默认空操作）。
3. **海量小对象**：296,475 个张量，各自走完整"读→转换→建缓冲→切分→上传"流程。

**排除项（有证据）**：不是硬盘慢（3.1 GB/s）；不是线程数不足（16/组，池大小 32）；不是 fopen 开销（仅 6%）。

---

## 4. 业界成熟方案（先调研结论）

| 来源 | 做法 | 可直接采用？ |
|---|---|---|
| **fastsafetensors（IBM Research，CLOUD 2025 论文）** | **把"一批磁盘上的张量"整块直接搬到显存，再用 DLPack 把缓冲直接包成张量对象**；I/O 与对象创建解耦、多 I/O 线程、按 NUMA 就近、可选 GDS | ✅ **这就是我们步骤 1 要做的事的成熟版本**（详见 §4.1） |
| vLLM 官方 `--load-format fastsafetensors` / `instanttensor` | vLLM 已内置两个官方加速加载器，改个命令行参数即可 | ⚠️ 本机 fastllm6 环境**没有 torch**（fastsafetensors 是 Python/PyTorch 库）→ 不能直接 `pip install` 用 |
| vLLM Issue #58726 | 定性同类问题："per-tensor H2D copies straight from safetensors mmap views" 很慢 | ✅ 印证判断 |
| vLLM PR #58868 | H2D 前**主动 fault 入页**，而非每次拷贝各自触发缺页 | ✅ 思路可用 |
| vLLM PR #19659 | `prefetch_auto`：**并行 mmap 预取** | ✅ 思路可用 |
| TensorRT-LLM ModelExpress | 跨 worker 权重共享，跳过重复读盘 | ❌ 官方明确不支持 MoE/量化 |
| llama.cpp PR #26003 | `--lazy-experts` 超内存 MoE 惰性加载 | ⚠️ 参考（PLE 已是此形态） |

来源链接见第 9 节。

### 4.1 fastsafetensors 调研结论（2026-10-02，官方原文核实）

**它是什么**：IBM Research 东京做的 safetensors 专用高速加载器，论文 CLOUD 2025（[arXiv:2505.23072](https://arxiv.org/abs/2505.23072)），
代码 [foundation-model-stack/fastsafetensors](https://github.com/foundation-model-stack/fastsafetensors)，已被 **vLLM 与 SGLang 官方集成**
（`--load-format fastsafetensors`）。

**官方原文给出的设计（论文 §III-A，与我们的步骤 0 结论一致）**：

> "we first transfer a group of tensor data from the file to GPU memory and then uses DLPack to instantiate them as tensor objects"
> —— 先把**一组**张量从文件搬到显存，再把这块连续缓冲**直接包成张量对象**（不再逐个读、逐个建对象）。

**它指出的与本次完全同源的三个病根（论文 §II-C，原文）**：

| 原文 | 对应我们实测到的现象 |
|---|---|
| Issue 1: "Instantiating tensors one by one in host memory"；"file prefetching relies on generic heuristics in Linux" | 逐张量 `fopen/fseek/fread/fclose`；147,457 次文件内回退打断预读 |
| Issue 2: "Preprocessing on the host CPU"、"excessive copying of small tensors" | 每张量耗时 772 微秒而纯 I/O 仅 49 微秒 |
| Issue 3: mmap 把整个文件映射进虚拟内存，"consuming host memory equivalent to the size of the weights" | 我们的 4 GiB 预算 / RSS 保护线 |

**官方量化收益（可直接引用的数字）**：

| 场景 | 结果 |
|---|---|
| 独立加载（Llama 7/13/70B、Falcon 40B、Bloom 176B） | **4.8x ~ 7.5x** 快于默认 safetensors |
| 4 卡 + GDS，Llama-70B | NVMe 读吞吐达 **26.4 GB/s** |
| vLLM 集成，4×L40S，Llama-2-13B | 启动 **12.39s → 4.74s** |
| vLLM 集成，1×A100 | 启动 **16.04s → 6.88s** |
| **无 GDS（纯 CPU 路径，AMD ROCm）** | GPT-2 Medium **1.28 → 6.02 GB/s（4.7x）**；GPT-2 **1.01 → 2.62 GB/s（2.6x）** |

**最关键的一条**：**无 GDS 也有 2.6~4.7x**（AMD 官方 report `docs/amd-perf.md`）。说明收益主要来自
**"合并成大块 + 多线程并行 I/O"**，而不是依赖 GPUDirect Storage —— 我们这台机器（SM75、无 GDS）**同样适用**。

**落地形态（论文 §III-A 原文）**：无 GDS 时用 **`pread` + 一块 160 MB 的、可做 DMA 的主机中转缓冲**（每 I/O 线程一块），
每 rank 最多 **16 个 I/O 线程**。→ 这正好印证：**`pread` 就是成熟方案选的读法**（即我们的 1a，而非 mmap）。

**为什么不能直接拿来用（已实测）**：fastsafetensors 是 **Python + PyTorch** 库；
本机 `fastllm6` / `fastllm5` 环境**都没有 torch**（`safetensors` 有、`torch` 无），项目里也没有 vendor 它。
把它装进来要往用户锁定的 conda 环境里加 torch —— **属于改用户环境，须用户批准**。
→ 因此当前方案是：**用我们自己的 C++ 实现同一套设计**（`pread` 大块 + 多 I/O 线程 + 一次缓冲切片分发），
并在文档里注明设计来源与出处；不引入新依赖、不动用户环境。

---

## 5. 实施步骤（分步、可独立回退）

### 步骤 0（前置）：两项确认 —— ✅ **已完成（2026-10-02，只读）**

> 自审发现：步骤 1 的可行性**未经验证**，动手前必须先确认，否则可能白改一轮。

**0a. 可行性确认 ✅ 完成**（结论详见 `STEP1-CODE-INVENTORY.md` §5.1）

| 问题 | 实测答案 |
|---|---|
| 同一文件内相邻张量的字节区间是否连续？ | **100% 首尾相接**：206/206 个文件、296,475 个张量，**空隙总和 = 0、最大单空隙 = 0**（两种独立实现复现） |
| 能否直接把张量合并成大块读？ | **能**，理论可合并覆盖率 **100%**。但**不能按"专家对"合并**（同一专家的 `weight` 与 `weight_scale` 相距平均 176.6 MB，按对合并会白读 176 MB/对）→ 必须**按整个文件顺序扫** |
| 运行期过滤会不会制造空洞？ | **不会**：实际加载 149,016 个张量（与既有服务日志 `"total":149016` **完全一致**），内部空隙仍为 **0**；被过滤掉的只有 3 个张量 / 590 KB |
| 现成的 `ReadFileRange` 能复用吗？ | **不能**：它按"单个张量"做边界校验（`streaming_load_budget.h:132-137`），且是 MTP 分块路径在用的接口 → **必须新增一个按绝对偏移读的入口**，不改动它 |
| 加载顺序需要改吗？ | **不需要**：`GetSortedItemNames()`（`src/model.cpp:1779`）已按 `(文件名, 文件内偏移)` 排序，`:4728` 主循环正是用它迭代 |
| 要改哪些读盘点？ | **5 个** `CreateBuffer*` 方法：`model.cpp:1637 / 1096 / 1365 / 1442 / 1560`（每个都各自 `fopen+fseek+fread+fclose`） |

**0b. 磁盘空闲窗口复标定 ✅ 完成**
- 在确认磁盘空闲的窗口（`/proc/diskstats` 5 秒采样读写扇区零变化）实测：专家分片整文件 **3.1 GB/s**、大文件 2 GiB **3.0 GB/s**（各测两次）。
- 落盘：`0b-disk-baseline-20261002-1250.txt`。基线口径维持 **3.1 GB/s**（纯读理论下限 43.6 秒不变）。

### 步骤 1：大块顺序读（首选，低风险）

- **改动位置**：`src/model.cpp` 的 `loadSafeTensorRange`（约 5056 行起）。
- **做法（二选一）**：
  - **1a（推荐）**：复用项目**已有**的 `ReadFileRange`（`include/utils/streaming_load_budget.h:123`，`open+pread+close`），把"该层在某文件中的连续区间"整块读入大缓冲，再切片给各张量（保持各张量缓冲语义不变）。
  - 1b：`mmap` + `MADV_SEQUENTIAL`（更彻底，消除 open 开销与回退；改动更大）。
- **针对**：147,457 次回退、4,053 次文件切换，以及磁盘空转窗口。
- **预期**：目标是让读盘时间**接近纯顺序读下限（43.6 秒）量级**。由于 110.9 s 这一拆分本身是推算（§2.1），**具体能省多少必须实测**；不预承诺数字。
- **风险**：低（只改读法，不碰算术；读错会立刻崩或校验失败，不会静默算错）。

### 步骤 2：读/转换/上传流水线（中风险，收益大）

- **改动位置**：`model.cpp:5595-5629` 的逐层循环 + `qwen4_exp.cpp:2080-2322` `PrepareThreadTpWeights`。
- **做法**：处理第 N 层时后台预读第 N+1 层；上传与下一层读取重叠。
- **前提**：需先确认 `PrepareThreadTpWeights` 的线程安全性（子代理指出其内部**无锁**，且注释称可与 loader 线程并发——**必须先验证**）。
- **预期**：再省 **40~80 秒**。
- **风险**：中（内存峰值上升，须守 4 GiB `StreamingLoadBudget` 与 24 GiB RSS 保护线）。

### 步骤 3：只预热 `model-bf16-*`（可选，低风险）

- **做法**：对该 14.9 GiB 施加 `POSIX_FADV_WILLNEED`。
- **预期**：收益小（专家族 63.3 GiB 装不进 62 GiB 内存）。
- **注意**：**PLE 不预热**（47.7 GiB 会吃光内存，且它按行按需读）。

### 步骤 4：明确不做

| 排除项 | 理由 |
|---|---|
| 每张量复用 fd / 去 fopen | 实测 fopen 仅占 6%（49 µs/张量） |
| 换 MoE 内核（反量化替 Marlin） | 改算术（乱码风险）且按复用率推算预期更慢 |
| 两组 PEX 并行加载 | 内存/CPU 峰值翻倍，有 OOM 风险；应在 1+2 后评估 |
| 换 FP8 权重 | 173 GB 装不下（PLE 走 SSD 后仍需 134 GB，10 卡余量约 2 GB） |

---

## 5.1 步骤 1a 实施与实测状态（2026-10-02 更新）

### 已完成的实现（默认关闭，关闭时行为与改动前逐字节相同）

| 产物 | 路径 | 说明 |
|---|---|---|
| 大块顺序预读数据源 | `include/utils/streaming_bulk_reader.h`（新增） | `pread` 大块 + 每线程一块 64 MiB 缓冲；照 fastsafetensors 设计；**默认关闭**（`FASTLLM_LOAD_BULK_READ=1` 才启用），块大小可用 `FASTLLM_LOAD_BULK_BYTES` 调整 |
| 加载器接入 | `src/model.cpp` | 5 个 `CreateBuffer*` 共 16 处读全部接入；未启用或失败即回落原 `fread` 路径 |
| 单元测试 | `test/basic/test_streaming_bulk_reader.cpp`（新增） | 字节一致、命中复用、回退重读、超限拒绝、双文件交错、块大小解析 |
| 真实文件比对工具 | `tools/tp5/bulk_read_real_file_check.cpp`（新增） | 对真实分片按加载器顺序逐个张量比对 bulk 读与直接 `pread` |
| 计量输出 | `src/model.cpp`（加载末尾） | `[Fastllm] bulk sequential read: enabled=… refills=… hits=… read_bytes=… fallback_reads=…` |

### 已验证 ✅

| 验证项 | 结果 |
|---|---|
| 编译（SM75、`-j36`） | 成功，`error:` 计数 **0** |
| CPU 回归（既有 11 项 + 新增 1 项 = 12 项 ctest） | **12/12 通过** |
| 真实文件逐字节比对（353,897,472 字节 / 1536 张量） | **完全一致**：`refills=6 hits=1530 read_bytes=357,662,720 fallback_reads=0 fallback_reasons=0`；换 8 MiB 块复测同样通过 |
| 离线三法对比（真实文件、热缓存） | 每张量精确 pread **1.44 GB/s** ｜ 完整窗口+命中复用 **4.22 GB/s** ｜ 整文件一次读 3.38 GB/s |

### 实机性能对比：**数据不可用（环境被外部占用），待重测** ⚠️

| 轮次 | 库 SHA 前 8 | 开关 | 时刻 | `weights_prepare` | `weights_load` | 判定 |
|---|---|---|---|---|---|---|
| 基线 | `e8e20919` | 关 | 04:57 | **94,260 ms** | **102,828 ms** | ✅ 干净可用 |
| 优化 | `64268742` | 开 | 05:11 | 96,397 ms | **1,218,369 ms 仍未完成（73%）** | ❌ **作废** |

**作废原因（实测证据，非推测）**：跑优化那轮时，**外部 `fastllm5` 进程（PID 1142729，`ftllm server Qwen3.8-27B-FP8`）正在读同一块 NVMe**，
实测其瞬时读数 **3246 MiB / 4 秒 ≈ 850 MB/s**、累计读到 31.2 GiB。两轮之间磁盘由空闲变为被外部占用，
因此 1,218 s 这个数字**不能归因于本次改动**，也不能据此判断快慢。**必须在磁盘空闲窗口重测。**

> 教训（已记入 EXPERIENCE）：`/proc/diskstats` 采样必须取"瞬时增量"而不是"累计值"——
> 累计值在两次采样间不变也可能只是采样窗口恰好落在空档，而外部进程可能随时开始读盘。
> 正确做法：开跑前用 `/proc/<pid>/io` 找到正在读盘的进程，并在整个 run 期间持续采样 diskstats。

同一轮里另外两处如实记录：
1. 那轮 GPU4 显存始终为 0、GPU5–8 停在约 10 GiB（stage0 第 5 卡没吃到显存），与"边读边传"的预期不符，需在干净重测中一并观察；
2. 一度有未被清理的进程持有 GPU5–8 各 3 MiB 显存（现已释放）。

**结论**：实现与正确性验证**已完成**；性能结论**空缺**，等磁盘空闲后按同样两轮 A/B 重测。

### 补测尝试（2026-10-02 13:47~13:52，两次均未取得数据）

| # | 时刻 | 配置 | 结果 |
|---|---|---|---|
| 1 | 13:47 | TP4 8 卡 chunk2048，批量读**关** | ❌ 启动失败：`FastLLM Error: Qwen4 TP could not prepare compact NVFP4 layer 24`（冷启动后 8 卡显存更紧，重演早前记录过的临界 OOM）→ **与本次改动无关** |
| 2 | 13:51 | TP5 10 卡 chunk128，批量读**关** | ❌ 门禁拒绝启动：GPU5–9 被外部进程 PID 26091 占用（每卡约 14.5 GB 显存、利用率 67~77%） |

**机器约在 13:41 重启过**（uptime 从 6 分钟起算），当时页面缓存是冷的、`/proc/*/io` 无读盘进程——本来是理想的干净窗口，但：
- 8 卡配置在冷启动下显存不够（失败 1，属既有临界问题，非本次改动引入）；
- 换 10 卡配置时，外部进程已在 13:47 之后重新占用了 GPU5–9 与磁盘。

**空闲判据（可复现）**：`/proc/<pid>/io` 增量窗口内无进程读盘 → 磁盘空闲；随后外部进程 PID 26091 出现 → 窗口关闭。
**下一步**：等 GPU5–9 与 NVMe 同时空闲的窗口，用 TP5 10 卡 chunk128（此前正式 PASS 的口径）跑两轮 A/B（先关后开，顺序固定并如实记录顺序偏差）。

---

## 6. 验证与回退（每步必过）

| # | 关卡 | 判据 |
|---|---|---|
| 1 | 编译 | SM75、`-j36`、`grep -ci 'error:' <log>` = 0 |
| 2 | CPU 回归 | **11 项 CTest + runner 14 项**全过 |
| 3 | **确定性输出比对** | 同一固定 prompt + 贪婪采样，改动前后**逐字节一致** |
| 4 | 冒烟 | 短请求必须返回 `391`（17×23） |
| 5 | 性能对比 | 加载串行段 vs 基线 **272.5 秒** |
| 6 | 回退 | git 备份点 **`ec2aec8f`**；异常即回退并验证恢复 |

---

## 7. 预期收益（**全部为推算，不构成承诺**）

| 场景 | 加载串行段 | 依据与可信度 |
|---|---|---|
| **现在** | **272.5 秒** | ✅ 实测（7 次 ±2.9%） |
| 步骤 1 后 | **无法给数**——必须实测 | 拆解基数 110.9 s 本身是推算（§2.1），故不给区间 |
| 步骤 1+2 后 | **无法给数**——必须实测 | 同上 |
| 理论下限 | **约 44 秒** | 纯算术：135.16 GB ÷ 3.1 GB/s（3.1 为复测值） |

**如实说明**：
1. 未找到业界公开的量化收益数字可引用；
2. 上一版方案里写的"省 50~80 秒""90~150 秒"**已被自审撤回**——因为它的计算基数（110.9 s 的读盘拆分）是**推算**，不是干净测量。**不拿推算当收益承诺。**
3. 唯一可靠的做法：**改完实测，与 272.5 秒基线对比**。

### 7.1 本次自审撤回/降级的三处

| 原表述 | 处理 |
|---|---|
| "读盘 110.9 s（40.7%）／CPU 161.6 s（59.3%）" | 降级为**推算**，并在 §2.1 说明其来源是已回滚的计时补丁 |
| "PLE 段 4.78 GB/s 证明顺序读快" | 补充前提：**含页缓存命中**，只证明读法快，不证明冷盘亦然 |
| "步骤 1 省 50~80 秒、1+2 到 90~150 秒" | **撤回**，改为"必须实测" |

同时**新增**了遗漏项：**步骤 0 前置确认**（`ReadFileRange` 跨张量区间可行性 + 磁盘空闲窗口复标定）。

---

## 8. 待用户拍板

| # | 事项 | 选项 |
|---|---|---|
| 1 | 先做哪一步 | **甲**：先做步骤 0（两项前置确认，不做代码改动）→ 再决定步骤 1（推荐）／**乙**：0+1 一起／**丙**：只做步骤 3 |
| 2 | 步骤 1 读法 | **1a**：复用/扩展 `ReadFileRange` 大块读（推荐）／**1b**：mmap + MADV_SEQUENTIAL |
| 3 | `EXPERIENCE.md` 记录 | git 提交／暂不提交 |
| 4 | **改动归属** | **甲**：维持隔离（只改 `fastllm-tp5-pp2`，符合既有边界）／**乙**：做完给 patch 供你合入主仓 `fastllm`（推荐，若你实际用主仓）／**丙**：直接改主仓（需你明确批准，且会碰主仓 4 项未提交改动） |

---

## 9. 参考来源

**首选成熟方案（本次调研新增，2026-10-02 经代理 `192.168.3.247:42049` 实测可访问）**
- fastsafetensors 论文（CLOUD 2025）：https://arxiv.org/abs/2505.23072 ｜ HTML 全文：https://ar5iv.labs.arxiv.org/html/2505.23072
- fastsafetensors 代码与 README：https://github.com/foundation-model-stack/fastsafetensors
- IBM Research 论文页（含摘要）：https://research.ibm.com/publications/speeding-up-model-loading-with-fastsafetensors
- vLLM 官方文档 · fastsafetensors 加载器：https://docs.vllm.ai/en/latest/models/extensions/fastsafetensor/
- vLLM 官方文档 · InstantTensor 加载器：https://docs.vllm.ai/en/latest/models/extensions/instanttensor/
- vLLM 集成 PR #10647：https://github.com/vllm-project/vllm/pull/10647

**同类问题的其他佐证**
- vLLM Issue #58726：https://github.com/vllm-project/vllm/issues/58726
- vLLM PR #58868：https://app.semanticdiff.com/gh/vllm-project/vllm/pull/58868/overview
- vLLM PR #19659：https://github.com/vllm-project/vllm/pull/19659
- TensorRT-LLM ModelExpress：https://nvidia.github.io/TensorRT-LLM/1.3.0rc28/features/model-express.html
- llama.cpp PR #26003：https://github.com/ggml-org/llama.cpp/pull/26003

---

## 10. 证据文件位置

| 内容 | 路径 |
|---|---|
| 读取特性与瓶颈判定（子代理 4 号主报告） | `evidence/pp2-io-timing-20261002/REPORT-读取特性与瓶颈判定.md` |
| 尺寸/头部/读放大/层汇总/mincore | `evidence/pp2-io-timing-20261002/*-summary.txt`、`mincore-residency.json` |
| 我的计时改动（已回滚，留档） | `evidence/pp2-io-timing-20261002/my-instrumentation.diff` |
| 加载计时原始运行 | `evidence/pp2-deploy-tp4/20261002-035440/server.log` |
| 干净库成功基线 | `evidence/pp2-deploy-tp4/20261002-041607/` |
