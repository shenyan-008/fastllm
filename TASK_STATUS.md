# 任务状态：fastllm/master 统一合并与指定回归（2026-10-07）

- [x] 核验主仓库处于 master，保留 `ac192d73` 及其全部历史成果。
- [x] 核验 `8eb81f11`、`da5c8955`、`e6591380` 均已进入 master，不重复合并、不回退。
- [x] `e4a9604e` 合入 `05ae3ea5`；`3a43a690` 合入 `047c5528`，唯一冲突同时保留 `prefillRemain` 与 `OnPersistentPrefixRestored`。
- [x] 全部本地分支 tip 和 detached worktree `5e81c371` 均为 master 祖先；父提交记录已留档。
- [x] SSD 六个核心文件与 `ac192d73` 的 Git blob 一致；GGUF、纯 TP、排空关闭及 Flash-Next 成果保留。
- [x] 当前 master 只用 SM75、36线程重新构建；Built target、error=0、架构 flags 符合要求。
- [x] 当前库官方 GGUF、streaming norm 两项 CPU 回归通过。
- [x] 当前库 TP4×PP2 默认与双 stage graph 各4个完整512输出，共8请求 PASS；原生token/文本/usage/finish与基线一致。
- [x] 库 SHA/maps、资源监测、清理均通过；两个模式无需重跑。
- [x] 更新根目录三份状态文档，归档本轮构建/CPU/GPU证据；本轮仅做统一合并与指定回归。

已验产品源码：`3a43a690`；构建/GPU运行 HEAD：`d41a323c`。当前库 `build-fastllm/tools/ftllm/libfastllm_tools.so`，SHA256：

`35b08ef8b94f868b871ff9d1a46eb8d56ff7d79c1d25045e8a115fb8f05472da`

默认长预填/输出第一轮254.82/21.76、第二轮347.51/22.09 tok/s；graph 第一轮258.08/42.73、第二轮365.63/44.32 tok/s。2000/100目标尚未达到。

本次用户要求的统一合并、构建和完整512-token回归已经完成。以下为继承项目待办，不属于“尚有分支未合并”：

- [ ] 当前新库 SSD GPU 无损矩阵与16K窗口复验；不能把旧库 r11 的33/33当成新库结果。
- [ ] 真实 GGUF+PP2 端到端与内存峰值、PP2双stage paged servingCache、SSD-disabled stub兼容。
- [ ] Flash-Next 2000+/100+性能目标、首轮预填因果定位、有效Nsight、Triton3.2依赖、早期Xid79根因。
- [ ] 256K由用户自行验收，本轮未跑。

SSD目标：「SSD不应该影响缓存,不应该让用户干等」。本轮 SSD GPU 空闲窗口 `X = Y`（没有新实测）；TP/PP 测试不证明 SSD 绝对零等待或断电在途不丢失。没有删除任何分支/工作区/保护资产，没有 push/rebase/reset，资产清理需单独授权。

证据入口：[MASTER-INTEGRATION](evidence/tp4-pp2-unification-20261006/MASTER-INTEGRATION-20261006-r1.json)、[MASTER-BUILD](evidence/tp4-pp2-unification-20261006/MASTER-BUILD-20261006-r1.json)、[MASTER-GPU-REGRESSION](evidence/tp4-pp2-unification-20261006/MASTER-GPU-REGRESSION-20261006-r1.json)。完整交接见 [AGENT_HANDOFF.md](AGENT_HANDOFF.md)。
