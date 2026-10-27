# 引导提示词：S03 F1a bounded staging 原语与开关 CPU 实现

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

你现在只执行 **S03：F1a bounded staging 原语与开关 CPU 实现**，不要执行其他 ID。

- 前置：S01+S02。缺失或漂移就写 BLOCKED 并停止。
- 允许：只实现 PinnedLease、普通 Data 独立拷贝边界、进程 128MiB/最多 2 lease/每 lease 64MiB、`FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC` 默认 off 和 host/T0 回退；暂不接真实调用。
- 禁止：F2、F1b、target、后台跨块重叠、GPU。
- 收据：源 diff、默认值/解析测试、CPU ownership receipt；pinned slice 不进入 delete[] Data。
- 失败动作：预算/错误/析构不闭合回 S02。

完成后报告源码、CPU/T0、构建、CUDA 正确性、性能、生产六栏状态，并只推荐下一个 ID。
