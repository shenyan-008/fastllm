# FastLLM P0 可逐项委派子方案与引导入口（2026-10-22）

> 这是给其他 AI 逐项执行的拆分版。每个 AI 只接一个 ID；前置收据未通过，不得开始后项。当前 R0 工具修正是 6+37 项 CPU 通过；R1/T0 没有通过收据。当前窗口因用户改为拆分计划而停止 R1/T0，失败原文保留；F1a 尚未开始。

## 顺序

S00 → S01 → S02 → S03 → S04 → S05 → S06 → S07 → S08 → S09 → S10 → S11 → S12 → S13 → S14 → S15 → S16 → S17

S07/S08/S09 是 F2 独立支线，不得与 F1a 混改；S14/S15 可只读封存。

## 状态分层

- 工具 CPU：R0 的 6+37；不能替代 R1。
- 原生实现：S03/S04/S08/S11/S12/S13 中实际源码 diff。
- 构建：只在获准后 S06/S09/S11/S12/S13。
- CUDA 正确性：只认对应 16K receipt。
- 性能/生产：只认 S16，其余均未验证。

## 总表

| ID | 目标 | 前置 | 允许 | 禁止 | 收据 | 失败动作 |
|---|---|---|---|---|---|---|
| S00 | 接管基线与权限冻结 | 无 | 只读核对，创建排他 RUN，备份保护文件和当前 diff | 任何源码/构建/服务/GPU/请求/缓存动作 | LIVE-BASELINE.json、保护文件 SHA、AUTHORIZATION-BOUNDARY.json | 日志或身份不清就停 |
| S01 | R1/T0 所有权与生命周期 CPU 反例模型 | S00 | 不调用 CUDA 的 owner/lease/有界队列/可控 future；至少 8 generation、慢消费者、乱序 producer/freeze/copy、enqueue/copy/RecordRange 异常、early return、abort、restore、remove、flush、destructor/shutdown、no-lock-join；加入会击穿错误实现的负例 | 原生源码、编译、服务、模型、GPU | R1-T0-RECEIPT.json：0 failure/error、旧 hash 不变、owner/deleter exactly once、pending=0、128MiB/2×64MiB 守恒、负例被拒绝 | 失败只修模型并保留失败收据，不进 S03 |
| S02 | D0 原生静态归属与 API 审计 | S01 | 只读审计 CompactTensor 入口、Data delete[]/CopyFrom、真实 stride/dtype/layout、producer stream、copy/event wrapper、fallback 和插入点；写出完整地图 | 任何源码改动、构建、CUDA | D0-AUDIT.md、源 SHA、原型/行号/未决项 | producer/stream/stride 无法闭合则 BLOCKED |
| S03 | F1a bounded staging 原语与开关 CPU 实现 | S01+S02 | 只实现 PinnedLease、普通 Data 独立拷贝边界、进程 128MiB/最多 2 lease/每 lease 64MiB、`FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC` 默认 off 和 host/T0 回退；暂不接真实调用 | F2、F1b、target、后台跨块重叠、GPU | 源 diff、默认值/解析测试、CPU ownership receipt；pinned slice 不进入 delete[] Data | 预算/错误/析构不闭合回 S02 |
| S04 | F1a GPU9 compact-copy 原生接入 | S03 | 只改草稿 compact snapshot：10 KV 张量/80 head 区间，保留 stride/dtype/layout；producer-ready→copy-stream wait→逐 head async→一次 join→CPU 复制到普通 Data；off/失败/超预算回旧同步 | target、F2、F1b/F4、跨块后台重叠、删除真实 copy | 改前后 diff、开关关闭旧路径证据、错误回退字段、源 SHA | API/ownership 缺口回 S02，不猜接口 |
| S05 | F1a host/T0 集成验证 | S04 | 只验证 stride/bytes/head、普通 Data 独立 owner、未 ready 不发布、错误/取消/队列/lease 回收、off 与旧路径静态等价 | 构建、服务、模型、GPU、性能 | F1A-CPU-RECEIPT.json、静态清单、失败反例 | 失败回 S03/S04 |
| S06 | F1a 构建与 16K CUDA 正确性 | S05 且当轮明确授权 | 新 build、SM75、30 线程；仅 F1a off/on 单变量 16K，保存 bytes/device/event/generation/hash/fallback | 100K、生产、F2/F1b/F3/F4 混改、放宽门槛 | BUILD-RECEIPT、16K correctness receipt；不填预期收益 | 失败回 S05/T0，不重跑长请求 |
| S07 | F2 唯一归属只读复核 | S02，可独立 | immutable SQLite/源码核对 allocation geometry、device、copyKind、10×4MiB、2080→4160；不能唯一归属就停在强候选 | 删除 copy、CUDA 池、F1a 混改、GPU | F2-ATTRIBUTION-RECEIPT.json、SQL/结果 | 未唯一归属明确 BLOCKED |
| S08 | F2 草稿 KV 容量策略源码与 CPU 几何 | S07 唯一归属且另有源码授权 | 只加 `FASTLLM_DFLASH_LONG_PREFILL_RESERVE_KV` 默认 off；保留旧 KV copy/stride/restore/abort；CPU 模拟首块、第二块、尾块、并发预算 | F1a/F1b/F3/F4、通用内存池、删 copy | F2-SOURCE-CPU-RECEIPT、开关/回退/geometry/hash | 预算或 restore 不闭合回 S07 |
| S09 | F2 16K 单变量正确性与分配证据 | S08 且另有实机授权 | 新包验证 allocation/free/bytes/geometry/KV hash/restore；保留真实旧 copy | F1a 同时 on、100K 定位 | F2-CUDA-RECEIPT | 失败回 S07/S08，不重跑长请求 |
| S10 | F1b generation/slot CPU 模型 | S06 通过；F2 独立 | CPU 状态机 Reserved→Freezing→Frozen→Copying→Ready→Published→Retired/Failed/Cancelled；target+draft 同 generation、page lease、hidden owner、队列 2、shutdown 顺序 | 真实 CUDA、后台接入、F4 旁路 | F1B-T0-RECEIPT | 失败不写 F1b native |
| S11 | F1b 原生影子槽与联合 checkpoint | S10 通过且另有授权 | generation 冻结 target/draft，job 持值对象/page lease；ready 前不可见；锁外 copy/join、短锁发布；`FASTLLM_ASYNC_SNAPSHOT_CHECKPOINT` 默认 off | F4 旁路、裸 context、锁内 join、F2 混改 | 源码 diff、CPU receipt、获准时 build/16K receipt | 生命周期/关停失败回 S10 |
| S12 | F3 peer/staged 路径审计与可选修法 | 先独立审计；另有授权才改 | 只读核对 peer capability 方向、force-staged、fallback、拓扑和 CUPTI；只有证据支持时才提一项独立修法 | 重复实现已有 peer、投影前移、F4 混改、物理直传臆测 | F3-AUDIT-RECEIPT；如改另出 source/CPU/correctness receipt | 证据不足保持未定位 |
| S13 | F4 draft overlap 与联合 checkpoint | S10/S11 通过 | 先 CPU hidden owner/draft lane；再独立 `FASTLLM_ASYNC_DFLASH_PREFILL_MATERIALIZE` 默认 off，target/draft 同 generation ready 后发布，覆盖文本/图文/decode/abort/restore/remove/shutdown | 只在 decode 前 join、共享 hidden 释放、全局锁内等待、F1a/F2 混改 | F4-T0/source/correctness receipts | generation mismatch 回 S10/S11 |
| S14 | F5 frequency 只读/产品决策 | 无，但不阻塞 F1a | 静态证明 chunk=2048、gate 仍一页；保持现值；产品另批才设计新门控/restore CPU | interval 32 宣称快照减半、改默认 | F5-STATIC-RECEIPT | 无产品批准不改 |
| S15 | F6 probe/guard 维护 | R0 已完成；只有漂移才动 | 核对 6+37 收据和 SHA；有改动才新 RUN 重跑 error/timeout/EOF/finish/usage/exit code | GPU、服务、长请求、覆盖旧收据 | F6-DRIFT-RECEIPT 或 no-rerun receipt | 无漂移不重跑 |
| S16 | 最终 16K 矩阵与唯一 100K | 所有选定项通过且另有授权 | 16K 冷/命中/abort/restore/flush/文本图文/并发；最后 100K 一次，固定首块锚点、逐秒 GPU5–8≥95%、尾段分母 | 用 100K 定位、失败后直接重跑、平均 NVML/HTTP200 替代 | FINAL receipts | 门槛失败回对应 T0/T1 |
| S17 | 交接与状态封存 | 每项结束 | 保存 actions、命令、SHA、diff、原始输出、失败、授权边界；写唯一下一入口 | 删失败、补数字、未验证写通过 | SUBPLAN-HANDOFF.md + manifest/SHA | 收据不完整则未完成 |

## 公共前置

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

## 每个 ID 的简版指令

### S00：接管基线与权限冻结

- 先决：无。
- 只做：只读核对，创建排他 RUN，备份保护文件和当前 diff。
- 禁止：任何源码/构建/服务/GPU/请求/缓存动作。
- 交付：LIVE-BASELINE.json、保护文件 SHA、AUTHORIZATION-BOUNDARY.json。
- 失败：日志或身份不清就停。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S01：R1/T0 所有权与生命周期 CPU 反例模型

- 先决：S00。
- 只做：不调用 CUDA 的 owner/lease/有界队列/可控 future；至少 8 generation、慢消费者、乱序 producer/freeze/copy、enqueue/copy/RecordRange 异常、early return、abort、restore、remove、flush、destructor/shutdown、no-lock-join；加入会击穿错误实现的负例。
- 禁止：原生源码、编译、服务、模型、GPU。
- 交付：R1-T0-RECEIPT.json：0 failure/error、旧 hash 不变、owner/deleter exactly once、pending=0、128MiB/2×64MiB 守恒、负例被拒绝。
- 失败：失败只修模型并保留失败收据，不进 S03。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S02：D0 原生静态归属与 API 审计

- 先决：S01。
- 只做：只读审计 CompactTensor 入口、Data delete[]/CopyFrom、真实 stride/dtype/layout、producer stream、copy/event wrapper、fallback 和插入点；写出完整地图。
- 禁止：任何源码改动、构建、CUDA。
- 交付：D0-AUDIT.md、源 SHA、原型/行号/未决项。
- 失败：producer/stream/stride 无法闭合则 BLOCKED。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S03：F1a bounded staging 原语与开关 CPU 实现

- 先决：S01+S02。
- 只做：只实现 PinnedLease、普通 Data 独立拷贝边界、进程 128MiB/最多 2 lease/每 lease 64MiB、`FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC` 默认 off 和 host/T0 回退；暂不接真实调用。
- 禁止：F2、F1b、target、后台跨块重叠、GPU。
- 交付：源 diff、默认值/解析测试、CPU ownership receipt；pinned slice 不进入 delete[] Data。
- 失败：预算/错误/析构不闭合回 S02。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S04：F1a GPU9 compact-copy 原生接入

- 先决：S03。
- 只做：只改草稿 compact snapshot：10 KV 张量/80 head 区间，保留 stride/dtype/layout；producer-ready→copy-stream wait→逐 head async→一次 join→CPU 复制到普通 Data；off/失败/超预算回旧同步。
- 禁止：target、F2、F1b/F4、跨块后台重叠、删除真实 copy。
- 交付：改前后 diff、开关关闭旧路径证据、错误回退字段、源 SHA。
- 失败：API/ownership 缺口回 S02，不猜接口。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S05：F1a host/T0 集成验证

- 先决：S04。
- 只做：只验证 stride/bytes/head、普通 Data 独立 owner、未 ready 不发布、错误/取消/队列/lease 回收、off 与旧路径静态等价。
- 禁止：构建、服务、模型、GPU、性能。
- 交付：F1A-CPU-RECEIPT.json、静态清单、失败反例。
- 失败：失败回 S03/S04。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S06：F1a 构建与 16K CUDA 正确性

- 先决：S05 且当轮明确授权。
- 只做：新 build、SM75、30 线程；仅 F1a off/on 单变量 16K，保存 bytes/device/event/generation/hash/fallback。
- 禁止：100K、生产、F2/F1b/F3/F4 混改、放宽门槛。
- 交付：BUILD-RECEIPT、16K correctness receipt；不填预期收益。
- 失败：失败回 S05/T0，不重跑长请求。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S07：F2 唯一归属只读复核

- 先决：S02，可独立。
- 只做：immutable SQLite/源码核对 allocation geometry、device、copyKind、10×4MiB、2080→4160；不能唯一归属就停在强候选。
- 禁止：删除 copy、CUDA 池、F1a 混改、GPU。
- 交付：F2-ATTRIBUTION-RECEIPT.json、SQL/结果。
- 失败：未唯一归属明确 BLOCKED。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S08：F2 草稿 KV 容量策略源码与 CPU 几何

- 先决：S07 唯一归属且另有源码授权。
- 只做：只加 `FASTLLM_DFLASH_LONG_PREFILL_RESERVE_KV` 默认 off；保留旧 KV copy/stride/restore/abort；CPU 模拟首块、第二块、尾块、并发预算。
- 禁止：F1a/F1b/F3/F4、通用内存池、删 copy。
- 交付：F2-SOURCE-CPU-RECEIPT、开关/回退/geometry/hash。
- 失败：预算或 restore 不闭合回 S07。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S09：F2 16K 单变量正确性与分配证据

- 先决：S08 且另有实机授权。
- 只做：新包验证 allocation/free/bytes/geometry/KV hash/restore；保留真实旧 copy。
- 禁止：F1a 同时 on、100K 定位。
- 交付：F2-CUDA-RECEIPT。
- 失败：失败回 S07/S08，不重跑长请求。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S10：F1b generation/slot CPU 模型

- 先决：S06 通过；F2 独立。
- 只做：CPU 状态机 Reserved→Freezing→Frozen→Copying→Ready→Published→Retired/Failed/Cancelled；target+draft 同 generation、page lease、hidden owner、队列 2、shutdown 顺序。
- 禁止：真实 CUDA、后台接入、F4 旁路。
- 交付：F1B-T0-RECEIPT。
- 失败：失败不写 F1b native。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S11：F1b 原生影子槽与联合 checkpoint

- 先决：S10 通过且另有授权。
- 只做：generation 冻结 target/draft，job 持值对象/page lease；ready 前不可见；锁外 copy/join、短锁发布；`FASTLLM_ASYNC_SNAPSHOT_CHECKPOINT` 默认 off。
- 禁止：F4 旁路、裸 context、锁内 join、F2 混改。
- 交付：源码 diff、CPU receipt、获准时 build/16K receipt。
- 失败：生命周期/关停失败回 S10。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S12：F3 peer/staged 路径审计与可选修法

- 先决：先独立审计；另有授权才改。
- 只做：只读核对 peer capability 方向、force-staged、fallback、拓扑和 CUPTI；只有证据支持时才提一项独立修法。
- 禁止：重复实现已有 peer、投影前移、F4 混改、物理直传臆测。
- 交付：F3-AUDIT-RECEIPT；如改另出 source/CPU/correctness receipt。
- 失败：证据不足保持未定位。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S13：F4 draft overlap 与联合 checkpoint

- 先决：S10/S11 通过。
- 只做：先 CPU hidden owner/draft lane；再独立 `FASTLLM_ASYNC_DFLASH_PREFILL_MATERIALIZE` 默认 off，target/draft 同 generation ready 后发布，覆盖文本/图文/decode/abort/restore/remove/shutdown。
- 禁止：只在 decode 前 join、共享 hidden 释放、全局锁内等待、F1a/F2 混改。
- 交付：F4-T0/source/correctness receipts。
- 失败：generation mismatch 回 S10/S11。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S14：F5 frequency 只读/产品决策

- 先决：无，但不阻塞 F1a。
- 只做：静态证明 chunk=2048、gate 仍一页；保持现值；产品另批才设计新门控/restore CPU。
- 禁止：interval 32 宣称快照减半、改默认。
- 交付：F5-STATIC-RECEIPT。
- 失败：无产品批准不改。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S15：F6 probe/guard 维护

- 先决：R0 已完成；只有漂移才动。
- 只做：核对 6+37 收据和 SHA；有改动才新 RUN 重跑 error/timeout/EOF/finish/usage/exit code。
- 禁止：GPU、服务、长请求、覆盖旧收据。
- 交付：F6-DRIFT-RECEIPT 或 no-rerun receipt。
- 失败：无漂移不重跑。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S16：最终 16K 矩阵与唯一 100K

- 先决：所有选定项通过且另有授权。
- 只做：16K 冷/命中/abort/restore/flush/文本图文/并发；最后 100K 一次，固定首块锚点、逐秒 GPU5–8≥95%、尾段分母。
- 禁止：用 100K 定位、失败后直接重跑、平均 NVML/HTTP200 替代。
- 交付：FINAL receipts。
- 失败：门槛失败回对应 T0/T1。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

### S17：交接与状态封存

- 先决：每项结束。
- 只做：保存 actions、命令、SHA、diff、原始输出、失败、授权边界；写唯一下一入口。
- 禁止：删失败、补数字、未验证写通过。
- 交付：SUBPLAN-HANDOFF.md + manifest/SHA。
- 失败：收据不完整则未完成。
- 完成后只推荐下一个 ID，写六栏状态和唯一下一入口。

