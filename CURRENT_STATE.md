# 当前状态：master 为唯一统一源码（2026-10-07）

仓库 `/mnt/nvme/LLM/0925/fastllm`，分支 `master`。全部本地分支 tip 和 detached worktree `5e81c371` 均为 master 祖先；Flash-Next 的 `ac192d73` 已合入，随后补合并 `e4a9604e`（草稿卡共享显存预留）与 `3a43a690`（实验批预填，默认关闭），没有遗漏本地分支。

已验产品源码 HEAD：`3a43a690134bec4d3d4d0f809aebe12c92310e2e`。构建/运行 HEAD：`d41a323c3c315e47f2fe72a5f0fcd8e9ecb856ef`；当前最终 HEAD 随文档证据归档推进，用 `git rev-parse master` 获取，产品源码不变。父提交完整记录见 [MASTER-INTEGRATION](evidence/tp4-pp2-unification-20261006/MASTER-INTEGRATION-20261006-r1.json)。

当前库：`build-fastllm/tools/ftllm/libfastllm_tools.so`。

SHA256：`35b08ef8b94f868b871ff9d1a46eb8d56ff7d79c1d25045e8a115fb8f05472da`

SM75、`make -j36 fastllm_tools` 构建通过；Built target、error=0、compute_75/sm_75 已核验。当前库的官方 GGUF 与 streaming norm 两项 CPU 回归通过。

当前库 TP4×PP2 默认和双 stage graph 共8个完整512-token请求 PASS。每模式两轮，短17/长6835输入；原生token IDs、文本、usage、finish_reason 全部匹配历史基线；库 maps/SHA、资源门禁及清理通过。固定 MTP1/chunk128/FP8 KV/greedy/8K/prefix_cache=false，没有改变比较口径。

| 模式 | 轮次 | 长预填充 tok/s | 长输出 tok/s |
|---|---:|---:|---:|
| default | 1 | 254.82 | 21.76 |
| default | 2 | 347.51 | 22.09 |
| graph | 1 | 258.08 | 42.73 |
| graph | 2 | 365.63 | 44.32 |

默认/graph 就绪时间112.309/111.129秒。完整结果见 [MASTER-GPU-REGRESSION](evidence/tp4-pp2-unification-20261006/MASTER-GPU-REGRESSION-20261006-r1.json)，本轮两个 run 禁止复跑。

SSD persistent/spill/prefetch/store/header/Python identity 核心文件保留 `ac192d73` 版本。官方 GGUF、纯 TP、排空关闭、TP5/PP2/MTP/图加速与部署成果已在统一历史中；没有用旧分支整文件覆盖主线。

本轮没有重跑当前库的 SSD GPU 无损矩阵、SSD 16K 空闲窗口或纯 TP 全矩阵。SSD r11 的 33/33 属于旧库证据，不能冒充当前库的新验收；本轮 GPU 回归的 `prefix_cache=false` 是 TP/PP 历史比较口径，不能作为 SSD 验收。SSD 目标仍为「SSD不应该影响缓存,不应该让用户干等」；本轮空闲窗口报告为 `X = Y`（未新增实测），不宣称绝对零等待或断电时在途写入不丢失。

继承未完成项：真实 GGUF+PP2 端到端及内存峰值、PP2 paged servingCache 双 stage 适配、SSD-disabled CloseAdmission stub 兼容、Triton 3.2 独立依赖、有效 Nsight kernel breakdown、早期 Xid 79 的根因。Flash-Next 2000 prefill / 100 decode tok/s 目标尚未达到。256K 由用户验收，本轮未运行。它们不属于本轮统一合并的新增实现范围。

旧分支/工作区、模型、证据和两份未跟踪 TP5 备份保留。统一合并任务完成；功能范围及旧来源研究见 [AGENT_HANDOFF.md](AGENT_HANDOFF.md)。不 push、不重写历史、不删除资产。
