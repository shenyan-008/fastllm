# Qwen3.5 前缀缓存三层合同

本文记录产品要求和当前实现的边界，作为后续修复、回退和验收的唯一口径。它对应
`SSD_CACHE_REWRITE_PLAN.md` 的最长前缀、分层恢复和持久性约束，以及交接记录中
“一本账＋三层数据”的要求。

用户可见的命中来源、提升目标、有效复用 token、SSD 读取/恢复速度和 user/debug 输出边界
由 [`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)
补充定义；三层存储语义和用户观测语义必须同时满足，不能用一个模糊 `tier` 字符串代替
来源段账本。

## 产品合同

前缀缓存有三个物理层：

| 层 | 位置 | 唯一职责 |
| --- | --- | --- |
| L1 | GPU paged KV 页池 | 保存当前正在使用的热 KV，容量由 GPU KV pool 决定 |
| L2 | 主机内存 | 只保存从 L1 回收/溢出的 GPU 页，作为 L1 的容量扩充 |
| L3 | SSD v4 | 保存已验证、可恢复的持久检查点 |

L2 不能作为 SSD 的预热中转层。启动时不能把 SSD 检查点预取进 L2；SSD 请求恢复
也不能走 `SSD → L2 → L1`。SSD 命中必须直接读取、校验并恢复到 L1：

```text
L1 回收页 → L2
L2 命中页 → L1
L3 SSD 命中 → L1
```

L1 和 L2 的有效容量可以叠加，但同一页不能因为“刚写入 L1”就同时长期占用 L2。
L2 的入账点是 L1 页真正被回收之前；D2H 完成后页面才成为可恢复的 L2 副本。

L1+L2 都满时，L2 只淘汰已经有 SSD `DURABLE` 副本、没有读写引用或迁移保护的旧页。
SSD 配额满时按 v4 检查点提交顺序从最早的安全存活检查点开始淘汰，追加 `ERASE` 后撤销
可见性，再由 Compact 按存活根的可达对象回收物理字节；不使用 TTL，也不永久保留某个
“最长检查点”。正在读、写、被 L1/L2 引用或仍是唯一可恢复副本的检查点必须跳过。

正常负载的第一目标是后台写盘速度高于检查点产生速度。D2H、哈希、打包、对象写入和
CommitActor 应流水并行，并报告 durable 延迟和待写积压；容量错误只是持续过载、设备故障
或没有安全回收页时的兜底。

命中选择必须以完整、连续、身份合法的前缀长度为准：

1. 查询当前 L1 可用前缀。
2. 查询 L2 可用前缀，但查询本身不能把 SSD 数据写入 L2。
3. 对尚未被本地层完整覆盖的部分实时查询 L3。
4. 在 L1、L2、L3 候选中选择最长有效前缀。
5. L2 候选被采用时，将它提升到 L1；L3 候选被采用时，直接恢复到 L1。

因此，L2 只有 131072 token 时，不能遮蔽 SSD 中更长的 157696 token 检查点。若
L1 能容纳 800K+ token，L2 能保存 131K 溢出页，逻辑可用覆盖应接近两者之和，
而不是被 L2 的容量截断。

“一本账”要求每个前缀页/节点能明确回答它当前位于 L1、L2 还是 L3，以及是否有
在途迁移、引用保护或持久化状态。L1 trie、L2 spill pool 和 L3 catalog 的状态
不能各自独立后再用一个模糊的 tier 字符串拼接结果。

## 当前实现的已知差距（2026-10-09）

当前部署日志显示：

```text
[Prefix SSD] startup prefetch complete: prefixes=1 host_cache=4.00 GiB L2=on.
[PrefixCache] hit: tier=L2(HOST) reused_tokens=131072.
```

同一 SSD catalog 中最大检查点已经达到 157696 token。因此 131072 是 4 GiB L2
容量造成的截断，不是 SSD 没有更长检查点。

源码中仍有以下不符合合同的路径：

- `src/models/qwen3_5_prefetch.inc` 在启动阶段从 SSD 读取检查点并调用
  `Import(..., hostOnly=true)`，再写入 L2。
- `src/models/qwen3_5_persistent.inc` 的 `Prepare` 在 L2 命中后直接返回，未比较
  SSD 中是否有更长候选。
- `src/models/qwen3_5_spill.inc` 当前使用 `onRecordPage` 在页写入 L1 时备份，
  而合同要求使用 L1 真正回收前的 `onRecyclePage` 作为 L2 入账点。
- 现有 ledger、GPU trie、L2 spill pool 和 SSD catalog 尚未合并为带层位置的单一
  页面账本。

这意味着当前版本的日志开关已经完成，但三层缓存合同尚未完成，不能把当前
`L2(HOST) 131072` 结果称为三层方案验收通过。

## 修复边界和验收

修复必须保持 SSD 后台写入、对象校验、DFlash/linear 状态、模型 identity、读取速度
和现有 v4 持久性语义。实现顺序应是：

1. 将 L2 spill 回调从 `onRecordPage` 改为 `onRecyclePage`，确认 D2H 期间页仍被引用保护。
2. 禁止启动预取和后台提示把 SSD payload 导入 L2；保留请求级 SSD 读取线程。
3. 让 SSD request import 只走 `hostOnly=false` 的直接 GPU 恢复路径。
4. 增加无副作用的 L1/L2 候选长度查询，比较本地候选和 L3 候选后选择最长者。
5. L2 采用时提升到 L1；L3 采用时直接进入 L1；两者都不能互相复制成中间层。
6. 补齐一本账的层位置、迁移状态、引用保护和持久化终态，并保持关闭服务时完整排空。

验收必须至少证明：

- 新请求不会启动 SSD→L2 预热；
- L1 回收页才会进入 L2；
- SSD 157696 检查点在 L2 只有 131072 时仍能直接恢复到 L1 并复用 157696；
- L2 恢复路径显示来源为 L2，随后 GPU 页面可用；
- L1/L2/L3 同时存在时选择最长有效前缀；
- 无 `write_skipped`、`gpu_pin_budget`、`v4_object_missing`、`parent-adopt failed`、
  `degraded` 或静默丢点；
- 既有 SSD v4 CPU 回归、日志开关回归和必要的最小 GPU smoke test 通过。

在上述验收完成前，产品状态应标为“日志改动已构建，三层合同待修复”，不能标为
“业界三层缓存已完成”。

## 并发验收口径（2026-10-11）

客户端同时建立多个 HTTP 连接，只证明请求层重叠；`alive/pending`、`max_batch`、HTTP200
和相同完成时间也不能单独证明 GPU 推理 continuous batching。真正的多并发必须同时给出：

1. 每个请求的发送、首 token、持续 token、结束时间线；
2. scheduler 每轮实际 batch size 与 active sequence 数；
3. GPU kernel/利用率采样，证明一个请求未结束时其他请求仍在推进；
4. 各请求输出和缓存账本正确，关闭时队列与资源排空。

在这些证据齐全前，三层缓存的多并发能力判定为“未验证”，不能把 16 条串行流量加 3
个同时发出的 HTTP 请求写成 19 路推理并发。
