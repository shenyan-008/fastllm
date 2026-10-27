> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口直接接手提示词

你接手 `/mnt/nvme/LLM/0925/fastllm` 的 `master`，继续完成 Qwen3.5 L1 GPU / L2 主机 / L3 SSD 前缀缓存成品。先完整读取：

`AGENTS.md`、`AGENT_HANDOFF.md`、`LIMITS.md`、`SSD_CACHE_REWRITE_PLAN.md`、`EXPERIENCE.md`、`docs/prefix-cache-three-tier-contract.md`、`docs/prefix-cache-three-tier-handoff-20261010.md`、`docs/prefix-cache-three-tier-handoff-20261010-r2.md`、`docs/prefix-cache-three-tier-handoff-20261011-r3.md` 和本文件。

当前事实：当前库 `/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so`，SHA256 `be7317deaa7e46524bf9634c397751367d868e29787c38ad4d8415fefaa20672`；构建 `/mnt/nvme/LLM/0925/make-ledger-rollback-diag-r2-j36.log`，真实 make rc=0/error=0；T0 `/mnt/nvme/LLM/0925/t0-ledger-rollback-diag-r2-20261011/` 五项 rc=0。核心 T1 run77/run78/run79/run80 已绑定当前库并取得 L1→L2、promotion、L3→L1、最长选择、失败隔离和账本证据。

正式 T2 `/mnt/nvme/LLM/0925/t2-a7b-20261011/t2-a7b` 使用旧库 `a7b60c…`，`FAIL_DRAIN_TIMEOUT`、driver 143；T2 只允许一次，禁止重跑。最终目标仍未完成。

关键纠正：16 路不是 16 并发；T2 lane A 的 16 条请求串行，lane C 的 3 个 HTTP 客户端线程同时发出，lane B 串行累积。旧 T2 和当前库压缩探针只证明请求层重叠/调度器存在多个 alive/pending，**没有证明三个请求的 GPU prefill/decode 是 vLLM 式 continuous batching**。下一步只做短压缩并发诊断，不跑 147456/256K、不重跑正式 T2：记录每请求 send/first-token/每 token/end 时间线、scheduler 每轮 batch size 与 active sequence、GPU0–4或5–9连续利用率和 kernel 活动；证明请求 A 未完成时 B/C 仍有 token 进展，才可判真正多并发。

每次报告必须分开写：产品/回归/文档冻结；已实现、静态审查、已构建、已运行验收；构建日志、真实 make rc、库 SHA；是否 SSH/启动自有服务/重启旧服务；每项 T0/T1 rc 和日志；未验证项。禁止 push、reset、整批提交旧 index、删除或恢复 evidence、改权重、重启旧服务。
