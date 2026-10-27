> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口接手提示词：L1/L2/L3 前缀缓存修复

你接手的是 `/mnt/nvme/LLM/0925/fastllm`。先读取：

- `AGENTS.md`
- `AGENT_HANDOFF.md`
- `LIMITS.md`
- `/mnt/nvme/LLM/0925/EXPERIENCE.md`
- `SSD_CACHE_REWRITE_PLAN.md`
- `docs/prefix-cache-three-tier-contract.md`

当前产品基线：

- `fastllm/master` = `968bba16bda6fbda8fd8f990538dea42ee30122f`
- 本地工作分支 `fix/ssd-request-restore-20261007` 与 master 同一提交
- 本地开发分支成果均已成为 master 的祖先
- `audit/official-master-20261009` 是官方上游对照分支，刻意不合入本地产品 master
- 不执行 push，不执行 reset，不恢复或删除仓库已有的 evidence 删除状态
- 当前提交包含前缀缓存日志级别开关、相关测试、日志文档和本三层缓存合同文档
- 当前提交**没有声称三层缓存合同已经实现或验收通过**

本窗口已拍板并优先落盘的补充合同见
[`docs/prefix-cache-three-tier-implementation-plan-20261009.md`](prefix-cache-three-tier-implementation-plan-20261009.md)：

- L1/L2 是互斥的运行时扩容；L1 有压力先迁移旧页到 L2，L1+L2 都满才淘汰 L2 旧页；
- 被淘汰页再次需要时 SSD 直接恢复到 L1，不经过 L2；SSD 临时 I/O buffer 不计入 L2；
- SSD 只保存完整、连续、页对齐的输入前缀，不保存生成 token；
- 正常负载优先提升后台 D2H、哈希、打包、提交流水的吞吐，目标是实时 durable；
- SSD 配额满时按最早写入的安全存活检查点 FIFO 淘汰，为新检查点让路；不使用 TTL，也不永久保留最长检查点；
- 正在读取、写入、被引用或仍为唯一可恢复副本的检查点必须跳过；v4 `ERASE` 后由 Compact 回收对象字节；
- 只有持续过载、设备故障或没有安全回收对象时才报告 `capacity_unavailable`。

上述是已确定合同，后续实现不应重新提出 TTL、永久保留最长检查点或 SSD→L2 预热方案。

当前构建产物：

```text
/mnt/nvme/LLM/0925/build-fastllm-master-20261009/tools/ftllm/libfastllm_tools.so
```

构建要求保持：SM75、`make -j30 fastllm_tools`。当前部署使用：

```text
PYTHONPATH=/mnt/nvme/LLM/0925/build-fastllm-master-20261009/tools
```

当前线上 SSD 目录和日志：

```text
/mnt/nvme/LLM/0925-runtime/deploy-ce887aec-20261009-live/cache
/mnt/nvme/LLM/0925-runtime/deploy-ce887aec-20261009-live/logs/ftllm-server.log
```

## 不可改变的产品合同

用户要求的是业界式“一本账＋三层数据”：

```text
L1：GPU paged KV 热缓存
L2：主机内存，只保存 L1 真正回收/溢出的页面
L3：SSD v4 持久缓存
```

硬约束：

1. L2 不能做 SSD 的预热中转层。
2. 禁止启动时 `SSD → L2` 预取。
3. SSD 命中必须直接 `SSD → L1`，不能 `SSD → L2 → L1`。
4. L1 页面只有在真正回收时才允许进入 L2；当前页刚写入 L1 时不能复制一份到 L2。
5. L2 命中必须提升到 L1 使用。
6. L1、L2、L3 候选要按完整、连续、身份合法的最长前缀选择；L2 的短命中不能遮蔽 SSD 中更长的有效检查点。
7. 一份页面账本必须能说明页面在 L1、L2、L3 或迁移/持久化在途状态；不能继续依靠两个独立账本和事后拼接 tier 文本冒充“一本账”。
8. L1 约 800K+、L2 约 131K 时，逻辑覆盖应可叠加；L2 容量不能把 SSD 命中截断成 131072。
9. 保留 DFlash、linear state、multimodal span、identity/provenance、v4 校验、SSD 后台写入和已有读写性能语义。

## 已确认的当前缺口

线上日志曾出现：

```text
[Prefix SSD] startup prefetch complete: prefixes=1 host_cache=4.00 GiB L2=on.
[PrefixCache] hit: tier=L2(HOST) reused_tokens=131072.
```

同一 SSD catalog 已有最大 `157696` token 检查点。因此 131072 是当前 L2 预取/提前返回造成的截断，不是 SSD 没有更长数据。

代码缺口位置：

- `src/models/qwen3_5_prefetch.inc` 启动阶段读取 SSD，调用 `Import(..., hostOnly=true)`，再把数据写入 L2。
- `src/models/qwen3_5_persistent.inc` 的 `Prepare` 在 L2 命中后直接 `return`，没有和更长 L3 候选比较。
- `src/models/qwen3_5_spill.inc` 当前挂的是 `onRecordPage`，页面刚写入 L1 就开始备份；应改用 `onRecyclePage` 作为 L1→L2 入账点。
- `src/models/qwen3_5_persistent.inc` / `src/models/qwen3_5_spill.inc` 的 ledger、GPU trie、host spill pool、SSD catalog 尚未形成统一层位置账本。

这不是旧的 140K 写入丢点问题的同一条路径。当前线上最新一次请求没有发现 `write_skipped`、`gpu_pin_budget`、`v4_object_missing`、`parent-adopt failed`、`capture skipped` 或 `degraded`；但三层读取合同仍未实现。

## 下一步必须按此顺序推进

1. 先做只读代码审计和 T0/T1 可提前复现判断，不直接跑 147456/256K 长 GPU 调试。
2. 将 L2 spill hook 改为 `onRecyclePage`，确认回收回调中 page lease、D2H event 和 page reuse 的所有权关系。
3. 删除/禁用 SSD 启动预取和后台提示到 L2 的路径；保留请求级 SSD read worker，但请求 Import 必须是 `hostOnly=false`。
4. 添加无副作用的 L1/L2 候选长度查询；只有比较完 L1/L2/L3 后，才决定提升 L2 或直接 SSD→L1。
5. SSD 直接恢复完成后，必须用现有 GPU page Record/restore 协议接入 L1；不得顺路写 L2。
6. 设计并实现单一层位置账本，记录页的 tier、迁移状态、引用保护、durable 状态和失败终态。
7. 先跑 CPU/store 回归，再用压缩 T1 验证回收、L2 溢出、最长 L3 选择和 direct-to-L1；最后才进行一次完整 GPU smoke/验收。
8. 每次改动后重新构建并保存库 hash；旧线上服务不自动重启，不能把旧日志当新代码证据。

## 必须达到的验收证据

- 启动日志不再出现 SSD 预热写入 L2。
- L2 只在 L1 页真正回收后增长。
- L2 131072、SSD 157696 同时存在时，请求实际复用 157696，来源为 L3，且恢复目的地为 L1。
- L2 命中时来源为 L2，恢复后 GPU L1 可用；不能只打印 tier 字符串而不证明 GPU 页面已接管。
- L1/L2/L3 同时有候选时选择最长有效连续前缀。
- `write_skipped=0`、`gpu_pin_budget=0`、`v4_object_missing=0`、`parent-adopt failed=0`、`degraded=0`，或每个异常都有明确、符合合同的终态。
- 输出正确性、SSD 读写速度、请求延迟和关闭排空都必须在新库上重新验证，历史证据不能继承为新版本通过。

新窗口第一步应报告：当前 HEAD、工作区状态、实际 Python/so 路径、当前缓存目录、三层合同缺口，然后再开始 T0/T1；不要把日志开关提交或旧的 `L2(HOST) 131072` 命中当成三层方案完成。
