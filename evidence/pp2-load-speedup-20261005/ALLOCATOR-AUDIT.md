# 竞技场候选与分片计时审计（2026-10-05）

## 范围和状态

本审计只读核对了真实模型配置、SafeTensors 头、竞技场源码、NVFP4 Marlin 前置条件和
`SplitMultiCudaWeight`。随后只在以下三个源码文件恢复了默认关闭的计时，未编译、未启动服务、未占用 GPU：

- `src/devices/multicuda/fastllm-multicuda.cu`
- `include/utils/load_stage_timing.h`
- `src/model.cpp`

修改前快照为 `timing-prechange/sha256.json`。当前最快已验收库仍是
`build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`，SHA256 前 16 位
`c9ec33ddec57b916`；16 MiB 竞技场的端到端实测 ready 为 `235884 ms`，证据为
`evidence/pp2-load-speedup-20261002/snake/arena/`。本次计时恢复没有新的速度或功能结论，必须由 root 重编并按门禁实测。

## 64 MiB 候选的真实算账

只使用模型目录 `/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4` 的只读数据。`config.json` 的
`hidden_size=2560`、`moe_intermediate_size=640`、`num_experts=512`、
`num_hidden_layers=48`。TP5 后每个 rank 的中间宽度为 `640/5=128`。

compact E4M3 每个专家的源分片（权重和尺度都计入）：

| 分片 | 权重字节 | E4M3 尺度字节 | 合计 |
|---|---:|---:|---:|
| gate+up（合并为 256×2560，即两份 128×2560，4-bit 打包） | 327680 | 40960 | **368640** |
| down（2560×128，4-bit 打包） | 163840 | 20480 | **184320** |
| 每专家 | 491520 | 61440 | **552960** |

每个 rank 每层为 `512×552960 = 283115520 B = 270 MiB`。源码
`qwen4_exp.cpp:2141` 起对张量名做 `std::set` 排序，实际 compact 专家先处理
`down_proj`，再处理合并后的 `gateup_proj`；按该顺序以 256 B 对齐模拟 bump 切片：

| 块大小 | 块数/每 rank·层 | 竞技场容量 | 总尾部碎片 | 非最后块碎片 | 最后一块碎片 |
|---|---:|---:|---:|---:|---:|
| 16 MiB（当前） | 18 | 288 MiB | 18.000 MiB | 2.879 MiB | 15.121 MiB |
| 64 MiB（候选） | 5 | 320 MiB | 50.000 MiB | 0.590 MiB | 49.410 MiB |

候选每个活跃 rank·层多占 `32 MiB`，一组 5 rank 同时多占约 `160 MiB`；这不是实测显存峰值，
必须在十卡门禁运行中重新确认。全模型有 `48×5=240` 个 rank·层单元，因此理论竞技场块数
`18×240=4320` → `5×240=1200`，减少 `3120` 次块分配和对应块释放。以已验收 16 MiB 日志的
`d_malloc=6960`、`d_free=4560` 作**仅计数推算**，候选约为 `3840`、`1440`；这不是速度收益承诺，
因为其余 cache 大块、回退分配和运行时条件不变性尚未实测。

真实 SafeTensors 头也核对了一个专家：down 权重 `[2560,320]` + scale `[2560,40]`，
gate/up 权重 `[640,1280]` + scale `[640,160]`；这与上述每 rank 270 MiB 的计算一致。模型目录
属于根目录 `DATA_PROTECTION.md` 的 ABSOLUTE 保护对象，本审计未写入该目录。

## 约束和路径核对

- `src/models/qwen4_exp.cpp:2286-2290` 只在 `compact && expertWeight` 时设置竞技场层，调用
  `SplitMultiCudaWeight(..., directLocalMemory=true, compact)`；重排后
  `qwen4_exp.cpp:2331-2350` 逐层 `ReleaseCudaWeightArena`。
- `timing-prechange/src/devices/multicuda/fastllm-multicuda.cu:1161-1173` 和 `:1374-1385` 对 direct local
  tensor 设 `directMemory=true` 后再 `Allocate()`；`src/fastllm.cpp:122-130` 的竞技场钩子
  条件严格是 `data.directMemory`，没有额外加入不可靠的 `isModelWeight`。
- `src/devices/cuda/moe/fastllm-moe-vllm-marlin.cu:2795-2810` 的
  `ValidateNvfp4E4M3Weight` 仍要求 `cudaData!=nullptr && directMemory && !cudaDataBorrowed`。
  本次计时恢复没有改变这个硬约束。
- 竞技场按 `(device, layer)` 保存块链；指针释放在
  `src/devices/cuda/fastllm-cuda.cu:5081-5084` 拦截，整层才由 `ReleaseCudaWeightArena` 统一释放。
  64 MiB 版本的常数由 root 另行修改；本文件没有改该分配策略。

## `SplitMultiCudaWeight` 的真实计时位点

计时开关统一由 `FASTLLM_LOAD_TIMING=1` 控制，关闭时不更新新增计数、不采样时钟，仍有布尔判断。新增
统计都写入 `LoadStageTiming` 的单一全局实例（定义在 `src/model.cpp`），避免两个构建目标各有
一份计数器。

| 统计 | 源码位置 | 口径 |
|---|---|---|
| `splitCalls` | `fastllm-multicuda.cu:1037-1075` | 真正开始分片后每次函数调用 1 次；已有本地 tensor 的快速返回不计 |
| `splitPeerUs` | `:1103-1126` | `cudaSetDevice`、`cudaDeviceCanAccessPeer`、`cudaDeviceEnablePeerAccess` 循环总耗时 |
| `splitAllocUs` | `:1179-1194`、`:1407-1421` | 每个 rank 的 local weight/bias `Allocate()` 及其前置构造，不包含源 tensor 转移 |
| `splitSegments/splitBytes` | 各分支每次真实 weight/scale copy 之前 | 计数实际提交的 weight/scale copy；字节为 1D `copyBytes` 或 2D `width×height`；bias 不计 |
| compact 行 | `:1311-1356` | NVFP4 row split；权重与尺度各一次 `cudaMemcpy`，`splitCompactRowCalls` 按 rank·张量分支计，`splitCompactRowCopyUs` 为该分支循环累计 |
| compact 列 | `:1517-1563` | NVFP4 compact column split；权重与尺度各一次 `FastllmCudaMemcpy2D`，`splitCompactColCalls` 按 rank·张量分支计，字节严格为 width×height |
| 来源类型 | `:1077-1081` | `splitCpuSourceCalls` / `splitCudaSourceCalls`，仅作路径校验 |

其他类型的普通 `cudaMemcpy`/`FastllmCudaMemcpy2D` 也在对应分支增加相同的 weight-copy
计数，因此总 `splitSegments/splitBytes` 不会把 compact 误判为“没走到”。分片函数的普通 CUDA
`FastllmCudaMemcpy2D` 定义在 `fastllm-multicuda.cu:98-193`：CUDA 路径使用同步
`cudaMemcpy2D`；跨设备失败才退回受限 host staging。不要把 `fastllm-cuda.cu:6565` 的另一
个设备到设备封装或其 `DeviceSync` 误算到本分片路径。

## 加载器最小补充计时

`src/model.cpp` 仅增加三个累计字段，输出明确标记 `scope=thread_sum`，不能把它们相加后冒充
启动墙钟：

- `dtype_parse`：`model.cpp:5172-5272`，每个 tensor mapping 的类型规则/自动 dtype/packed
  metadata 解析；不在每条 rule 内开计时器。
- `merge_process`：`model.cpp:5475-5628`，从 merge rule 扫描到实际合并、释放输入和回调前的
  整体工作；这是线程累计耗时，内部等待另计但会与该区间重叠。
- `locker_wait`：`model.cpp:4983-4986` 的 loader `locker.lock()` 包装，以及同一 HF loader
  里合并/特殊注册的锁点；不改变锁顺序和持锁范围。

默认未设置 `FASTLLM_LOAD_TIMING` 时不打印新增 detail 行，也不执行 `ScopedLoadTimer` 的时钟
采样；计时器的 `Stop()` 只防止同一阶段重复累计，不改变业务控制流。

## 可靠性和回退

已有 16 MiB 真实验收已证明：贪吃蛇响应 1560 字符与基线逐字节一致、usage `17/529/512`、
`finish_reason=length`、无替换字符、CUDA 错误 0、预算峰值 `1481068544 B`。64 MiB 目前没有
实测，不能宣称可用或更快。下一次由 root 按 `make -j36 fastllm_tools` 构建，核对库后仅用门禁
脚本加载；若 ready 高于 `235884 ms`、模型加载失败、输出不等、CUDA/显存/主机预算门槛失败，则保留证据并恢复
`timing-prechange` 与 root 的 64 MiB 源码快照，不采用该版本。

静态审查发现的风险仅为待确认条件，不是现有故障结论：竞技场链的 key 没有 model 实例标识，
同进程同时加载两个模型若共享 device/layer 会混用链；`SetCudaWeightArenaLayer` 不是 RAII，
split 若抛异常且进程继续运行，会跳过 TLS 复位；竞技场 mutex 包住裸分配，未来若与 NCCL 活跃
集合通信同时运行，需专门复核锁与隐式同步。当前层级串行加载和成功贪吃蛇实测没有证明这些
条件实际发生，本次没有调整相关行为。Marlin 完成同步后清掉源 tensor 指针，再释放块的顺序在
当前路径中保留；本次新增计时没有额外 CUDA API 或业务锁。

## 本次最小静态验收

工具验证结果：`git diff --check` 通过；将本次新增的计时与计数行剥离后，两份业务源码
（multicuda、HF loader）与 `timing-prechange` 的原文件逐字完全相同。分片权重/尺度 copy 共
16 个源码调用位点，16 个位点都有紧邻的 `recordSplitCopy`；新增 detail 行的 9 个 printf
格式参数与 9 个实参匹配。64 MiB 的运行可靠性与新字段的真实非零值未在本审计里验证。

root 编译后应核对所有包含 `load_stage_timing.h` 的相关对象确实重编，特别是
`fastllm-multicuda.cu` 在两个 CMake 目标中的对象；`nm -C` 中
`GetLoadStageTiming` 保持单一全局定义，并通过 `strings` 查到
`load stage detail`、`split_compact_row`、`split_compact_col`、`dtype_parse`、
`merge_process`、`locker_wait`。最终的新库 SHA、门禁实测和可靠性结果应写进本次速度历史。
