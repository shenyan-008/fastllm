# 引导提示词：S13 F4 draft overlap 与联合 checkpoint

# 公共执行纪律（每个子方案提示词都必须执行）

你是当前子方案的唯一执行者，只做收到的一个 ID，不要顺手实现后续项。工作目录 `/mnt/nvme/LLM/0925`，源码仓库 `/mnt/nvme/LLM/0925/fastllm`。先完整读取：

- `fastllm/docs/inference-p0-implementation-next-window-20261022.md`
- `fastllm/docs/inference-p0-handoff-20261022.md`
- `fastllm/docs/inference-p0-fix-plan-20261022.md`
- `fastllm/docs/inference-p0-implementation-design-20261022.md`
- `fastllm/docs/inference-p0-subplans-20261022.md`

开始前重新核对 live Git、/proc、端口、maps、库 SHA、GPU；历史 PID/显存/授权不沿用。复制 `/mnt/nvme/LLM/0925/logs/p0-implementation-handoff-20261022T022816Z/audit_exec.py` 到自己新建的排他 RUN：`logs/p0-<id>-<UTC>-<random>/`。每次读取、修改、测试和失败退出都通过 runner，runner 必须先写并 fsync `/mnt/nvme/LLM/0925/logs/actions.jsonl` 与 RUN/actions.jsonl。失败、取消、超时原文保留。

保护现有五个 native 差异：`include/fastllm.h`、`include/models/basellm.h`、`include/utils/checkpoint_trace.h`、`src/fastllm.cpp`、`src/models/basellm.cpp`；保护 `evidence/ple-ssd-20261001/` 下 57 项历史删除。禁止 reset/clean/stash/批量暂存/覆盖旧日志、SQLite、rep、SSD。源改动前备份原文、SHA、diff 和 Git 状态。

本提示只授予本 ID 的源码/CPU/只读范围，不自动授予构建、服务启停、部署、模型请求、SSD 写入或 GPU。实机前先判定 T0/T1 能否提前复现，能复现就不得直接跑 GPU。获准构建只准 `/mnt/nvme/LLM/0925/build/` 全新目录、`-DCMAKE_CUDA_ARCHITECTURES=75`、`--parallel 30`；实机输入只来自 `/mnt/nvme/LLM/0925/测试`，缓存只来自 `/mnt/nvme/LLM/0925/SSD`。

报告必须分开写：源码实现、CPU/T0、构建、CUDA 正确性、性能、生产验收；未做写未验证。HTTP 200、ready、CPU 通过、包存在都不能替代性能或生产验收。完成时保留 stdout/stderr、退出码、测试计数、SHA、diff、资源收尾和下一 ID。

## 本次只执行

你现在只执行 **S13：F4 draft overlap 与联合 checkpoint**，不要执行其他 ID。

- 前置：S10/S11 通过。缺失或漂移就写 BLOCKED 并停止。
- 允许：先 CPU hidden owner/draft lane；再独立 `FASTLLM_ASYNC_DFLASH_PREFILL_MATERIALIZE` 默认 off，target/draft 同 generation ready 后发布，覆盖文本/图文/decode/abort/restore/remove/shutdown。
- 禁止：只在 decode 前 join、共享 hidden 释放、全局锁内等待、F1a/F2 混改。
- 收据：F4-T0/source/correctness receipts。
- 失败动作：generation mismatch 回 S10/S11。

完成后报告源码、CPU/T0、构建、CUDA 正确性、性能、生产六栏状态，并只推荐下一个 ID。
