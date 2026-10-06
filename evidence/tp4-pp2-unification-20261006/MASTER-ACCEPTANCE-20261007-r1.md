# 当前 master 统一合并验收（2026-10-07）

全部本地分支 tip 与 detached worktree `5e81c371` 均为 master 祖先。最后产品合并提交 `3a43a690`；构建与运行 HEAD `d41a323c3c315e47f2fe72a5f0fcd8e9ecb856ef`。末尾归档提交只更新证据和三份根文档；最终 HEAD 以 `git rev-parse master` 为准。

合并父提交：

- `e4a9604eaf9228f9e8569e9044793a2125a4e5bc` ← `ac192d73e633838d14ea2ad58ff7b38ef8f5a7eb`、`05ae3ea557b4bea2ce7dd0bb66a9a22de818b36b`。
- `3a43a690134bec4d3d4d0f809aebe12c92310e2e` ← `e4a9604eaf9228f9e8569e9044793a2125a4e5bc`、`047c552846092f8485e3afb43348292619af7925`。
- `d41a323c3c315e47f2fe72a5f0fcd8e9ecb856ef` ← `3a43a690134bec4d3d4d0f809aebe12c92310e2e`。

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

SM75、`cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..`、`make -j36 fastllm_tools`；Built target、error=0。当前库 SHA256：`35b08ef8b94f868b871ff9d1a46eb8d56ff7d79c1d25045e8a115fb8f05472da`。

当前库两项 CPU GGUF/norm 回归 PASS。GPU预判：T0不覆盖MTP CUDA/NCCL/PP/graph；8K+完整512输出提前覆盖约384-token崩溃路径，未跑256K。实际使用当前仓库自己的库，默认/graph各两轮，17/6835输入，每个完整512输出，共8请求PASS，与历史原生token/文本/usage/finish一致。resource_errors为空，cleanup remaining为空，library maps当前库，SHA前后一致。

| 模式 | 轮次 | 长预填充 tok/s | 长输出 tok/s |
|---|---:|---:|---:|
| default | 1 | 254.82 | 21.76 |
| default | 2 | 347.51 | 22.09 |
| graph | 1 | 258.08 | 42.73 |
| graph | 2 | 365.63 | 44.32 |

默认/graph startup ready=112.309/111.129秒。直接证据：[MASTER-BUILD-20261006-r1.json](MASTER-BUILD-20261006-r1.json)、[MASTER-CPU-PROVENANCE-20261006-r1.json](MASTER-CPU-PROVENANCE-20261006-r1.json)、[MASTER-GPU-REGRESSION-20261006-r1.json](MASTER-GPU-REGRESSION-20261006-r1.json)。两个run目录已使用，未重复测试。

SSD六个核心文件blob与`ac192d73`一致，纯TP/GGUF/排空关闭及Flash-Next成果均在master历史，未整文件用旧版本覆盖。所有原分支、旧工作区、保护备份和嵌套资产保留，未push、未改写历史。

本轮没有重跑当前库的 SSD GPU 无损矩阵、SSD 16K 空闲窗口或纯 TP 全矩阵。SSD r11 的 33/33 属于旧库证据，不能冒充当前库的新验收；本轮 GPU 回归的 `prefix_cache=false` 是 TP/PP 历史比较口径，不能作为 SSD 验收。SSD 目标仍为「SSD不应该影响缓存,不应该让用户干等」；本轮空闲窗口报告为 `X = Y`（未新增实测），不宣称绝对零等待或断电时在途写入不丢失。

继承未完成项：真实 GGUF+PP2 端到端及内存峰值、PP2 paged servingCache 双 stage 适配、SSD-disabled CloseAdmission stub 兼容、Triton 3.2 独立依赖、有效 Nsight kernel breakdown、早期 Xid 79 的根因。Flash-Next 2000 prefill / 100 decode tok/s 目标尚未达到。256K 由用户验收，本轮未运行。它们不属于本轮统一合并的新增实现范围。

本次统一合并任务已完成，无待合并本地分支。当前状态以根目录 AGENT_HANDOFF.md、CURRENT_STATE.md、TASK_STATUS.md 为准；历史来源STATUS/CONTINUE中的尚待合入及旧库状态仅作历史记录。
