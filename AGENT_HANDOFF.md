# fastllm/master 统一合并交接（2026-10-07）

唯一开发仓库：`/mnt/nvme/LLM/0925/fastllm`；当前分支：`master`。全部本地分支提交已进入 master，无待合并本地分支。用户给出的 `ac192d73` 是本轮起点，不能回退到它或重复合并 Flash-Next 分支。

已验产品源码提交：`3a43a690134bec4d3d4d0f809aebe12c92310e2e`；构建及 GPU 运行 HEAD：`d41a323c3c315e47f2fe72a5f0fcd8e9ecb856ef`。后续为本轮证据与文档归档提交，产品源码不变；最终 HEAD 用 `git rev-parse master` 核验。

## 合并与保留成果

`e6591380`/`ac192d73` 已包含 TP5/PP2、MTP、PP2 图加速、`8eb81f11` 的约384-token MTP CUDA 空指针修复、`da5c8955` 的部署加载优化（来源实测235.884→119.758秒），以及 SSD、官方 GGUF、纯 TP、排空关闭成果。

本轮补合并：`e4a9604e` 合入 `05ae3ea5` 草稿卡共享显存预留；`3a43a690` 合入 `047c5528` 长预填分块并批。唯一冲突在 `src/models/basellm.cpp` 的前缀恢复处，同时保留 `prefillRemain` 更新和 `OnPersistentPrefixRestored(ctx)`。`FASTLLM_QWEN35_BATCH_PREFILL` 仍默认关闭。`d41a323c` 记录祖先盘点及当前库回归入口。

`e4a9604e` 的两个父提交为 `ac192d73`、`05ae3ea5`；`3a43a690` 的两个父提交为 `e4a9604e`、`047c5528`；`d41a323c` 的父提交为 `3a43a690`。完整提交号、分支祖先及 SSD 核心文件保护记录见 [evidence/tp4-pp2-unification-20261006/MASTER-INTEGRATION-20261006-r1.json](evidence/tp4-pp2-unification-20261006/MASTER-INTEGRATION-20261006-r1.json)。

| 本地分支 | tip | 已是 master 祖先 |
|---|---|---|
| `exp/batch-prefill-dflash` | `047c5528` | 是 |
| `feat/dflash-draft-gpu4` | `05ae3ea5` | 是 |
| `feat/qwen38-tp4-pp2-unified-master-in-fastllm` | `ac192d73` | 是 |
| `feat/ssd-durable-backup-verified` | `4fd23929` | 是 |
| `feat/ssd-prefix-cache` | `bb1d41f5` | 是 |
| `feat/ssd-write-core-v4` | `88434443` | 是 |
| `fix/multimodal-prefix-cache` | `2d17ab94` | 是 |
| `official/master` | `b5765324` | 是 |

Detached worktree 的 `5e81c371` 也已在 master 历史。SSD persistent、spill、prefetch、store、header、Python identity 六个核心文件 Git blob 与 `ac192d73` 相同。两个旧 worktree、两个未跟踪 TP5 备份及嵌套资产保留；不删除、不 push、不重写历史、不合并远端平台分支。

## 当前 master 的构建与实测

库：`build-fastllm/tools/ftllm/libfastllm_tools.so`；SHA256：

`35b08ef8b94f868b871ff9d1a46eb8d56ff7d79c1d25045e8a115fb8f05472da`

严格执行 `cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..`、`make -j36 fastllm_tools`，日志含 `[100%] Built target fastllm_tools`，`error:` 数量为0，实际编译 flags 为 compute_75/sm_75。证据见 [evidence/tp4-pp2-unification-20261006/MASTER-BUILD-20261006-r1.json](evidence/tp4-pp2-unification-20261006/MASTER-BUILD-20261006-r1.json)。无需为文档提交重复构建。

当前库的 `test_qwen4_gguf`、`test_qwen4_streaming_norm` 两项 CPU 回归通过；GGUF scratch 副本仅调整临时 fixture 路径，原测试源码未改。见 MASTER-CPU-PROVENANCE 与两个 CPU 日志。

GPU 预判：T0 无法覆盖真实 MTP CUDA commit、NCCL/PP 双 stage 和 graph replay；8K 上下文、完整512输出可提前覆盖已知384附近崩溃，无需256K长跑。使用当前 master 自己的库、`fastllm6/bin/python`，物理卡0,1,2,3,5,6,7,8；逻辑 PP 组 `cuda:0,1,2,3;cuda:4,5,6,7`；float16 activation、FP8 KV、MTP1、chunk128、greedy、prefix_cache=false、端口18107。

默认与双 stage graph 各两轮，每轮17/6835输入，各完整512输出，共8请求 PASS；与历史同口径基线逐个比较原生 token IDs、文本字节、usage、finish_reason 全相等。库 SHA 前后匹配，maps 指向当前 master 库，resource_errors 为空，cleanup 无残留。两个 run 目录均已使用，禁止复跑。

| 模式 | 轮次 | 长预填充 tok/s | 长输出 tok/s |
|---|---:|---:|---:|
| default | 1 | 254.82 | 21.76 |
| default | 2 | 347.51 | 22.09 |
| graph | 1 | 258.08 | 42.73 |
| graph | 2 | 365.63 | 44.32 |

默认/graph 启动就绪分别为112.309/111.129秒。实测及命令、请求、完整输出、原生token、资源和清理见 [evidence/tp4-pp2-unification-20261006/MASTER-GPU-REGRESSION-20261006-r1.json](evidence/tp4-pp2-unification-20261006/MASTER-GPU-REGRESSION-20261006-r1.json) 及 `gpu-master-default-20261006-r1/`、`gpu-master-graph-20261006-r1/`。不能借旧来源库的结果冒充本轮新库结果。

## 边界与后续

本轮没有重跑当前库的 SSD GPU 无损矩阵、SSD 16K 空闲窗口或纯 TP 全矩阵。SSD r11 的 33/33 属于旧库证据，不能冒充当前库的新验收；本轮 GPU 回归的 `prefix_cache=false` 是 TP/PP 历史比较口径，不能作为 SSD 验收。SSD 目标仍为「SSD不应该影响缓存,不应该让用户干等」；本轮空闲窗口报告为 `X = Y`（未新增实测），不宣称绝对零等待或断电时在途写入不丢失。

继承未完成项：真实 GGUF+PP2 端到端及内存峰值、PP2 paged servingCache 双 stage 适配、SSD-disabled CloseAdmission stub 兼容、Triton 3.2 独立依赖、有效 Nsight kernel breakdown、早期 Xid 79 的根因。Flash-Next 2000 prefill / 100 decode tok/s 目标尚未达到。256K 由用户验收，本轮未运行。它们不属于本轮统一合并的新增实现范围。

本次统一合并、构建及指定 TP4×PP2 回归已完成。后续从本 master 继续；历史 STATUS/CONTINUE-PROMPT 中“尚未进入 master”“库尚未构建”不再是当前状态。资产清理仍需用户单独授权。
