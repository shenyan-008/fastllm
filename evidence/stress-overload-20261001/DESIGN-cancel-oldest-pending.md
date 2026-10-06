# 实现设计：store 层 `CancelOldestPending()`（保最新、丢最旧的后半件）

状态：**只读梳理完成，代码未写**。生成 2026-10-01。依据 `src/utils/disk_prefix_cache.cpp` 实测行号。

## 1. 已核实的内部结构（store 备菜流水线）

| 符号 | 位置 | 作用 |
| --- | --- | --- |
| `struct PrepJob` | :2165-2178 | 一笔"已受理未持久化"作业；字段含 `started`（备菜线程已开工）、`heldBytes`（受理时算出的在途字节上界）、`result`（`shared_ptr<CommitResult>`） |
| `std::deque<std::shared_ptr<PrepJob>> pipeline` | :2179 | **唯一的 FIFO，受理顺序** |
| `pipelineMutex` / `pipelineHeldBytes` | :2180/:2187 | 保护 + 在途字节账本（P3-B） |
| `NextUnstartedLocked()` | :2361 | 取最早的未开工作业（`PrepLoop` 用它） |
| `EnqueuePipeline()` | :2335-2356 | 受理；**背压时在队首出队并扣减 `pipelineHeldBytes`**（:2346）——现成的"丢最旧"先例 |
| `ReapPending()` | :2308-2333 | 在队首收尾并扣减 `pipelineHeldBytes`（:2323） |
| `struct CommitResult` | :2149-2156 | `mutex / done(cv) / finished / ok / error / sequence` |
| `InFlight()` | :2393-2396 | 只读 `pipelineHeldBytes`（模型层 `store->InFlightBytes()` 用它） |

## 2. 建议实现（store 层，约 25 行）

```cpp
// §保最新（2026-10-01）：取消**最老的、尚未开工的**已受理作业，把额度让给更新的检查点。
// 只取消 !started 的：已开工的正在被 actor 持久化，动它会破坏"投递顺序=受理顺序"。
bool CancelOldestPending(uint64_t *freedBytes, std::string &error) {
    error.clear();
    if (freedBytes) *freedBytes = 0;
    std::lock_guard<std::mutex> lock(pipelineMutex);
    if (pipelineStopping) { error = "v4_prep_stopping"; return false; }
    for (auto it = pipeline.begin(); it != pipeline.end(); ++it) {
        const std::shared_ptr<PrepJob> &job = *it;
        if (!job) continue;
        if (job->started) break;          // 前面有已开工的 ⇒ 不能越过它取消（保序）
        const uint64_t released = job->heldBytes;
        pipelineHeldBytes -= released;    // 与 ReapPending/背压同口径归还
        if (job->result) {
            std::lock_guard<std::mutex> doneLock(job->result->mutex);
            job->result->finished = true;
            job->result->ok = false;
            job->result->error = "v4_cancelled_oldest";   // 等待方必须被唤醒且拿到明确原因
            job->result->done.notify_all();
        }
        pipeline.erase(it);
        if (freedBytes) *freedBytes = released;
        pipelineCv.notify_all();
        return true;
    }
    error = "v4_no_cancellable_pending";   // 队列为空/全已开工 ⇒ 无牺牲者
    return false;
}
```

要点：**不删已持久化数据**（只对未开工作业）；**归还额度**；**唤醒等待方并给明确原因**；返回失败时调用方必须保持 fail-closed（丢最新并打印 `host_budget_no_victim`）。

## 3. 模型层接法（`qwen3_5_persistent.inc` 的 `Capture`）

现有：`hostBudgetExceeded` → 直接 `++skipped; return;`（丢最新）。
改为：

```
if (hostBudgetExceeded && !closed && !stopping && admission == Accepted) {
    uint64_t freed = 0; std::string cancelError;
    if (store && store->CancelOldestPending(&freed, cancelError) && freed >= 缺口) {
        // 额度已腾出：重新计算预算后继续受理（最新那笔被保住）
        ++cancelledOldest;   // 新增计数，watermark 行打印
    } else {
        // 无牺牲者（队列空/全已开工）→ 保持现状：丢最新，但必须可见
        // 打印 reason=host_budget_no_victim
    }
}
```

**实测背景**（决定为什么必须做 store 层）：目标负载下丢点发生时 `queued_jobs=0`、预算被 `store_inflight`(398 MiB) 占满 ⇒ **模型层队列里没有牺牲者**，只能在 store 层取消。

## 4. 验证计划（用户要求：CPU 用例 + 压测复跑）

1. **CPU 用例**（新增到 `test/basic/test_disk_prefix_store_v4.cpp`）：
   - 提交 3 笔、顶满 FIFO 深度 2（不 Reap）→ 调 `CancelOldestPending` → 断言：返回 true、`freedBytes == 最老那笔的 heldBytes`、`InFlightBytes()` 相应下降、**最老那笔等待方拿到 `v4_cancelled_oldest`**、最新两笔仍可正常 Reap 且逐字节可读；
   - 已开工（started）时调 → 断言返回 false + `v4_no_cancellable_pending`；
   - 取消后再提交新的一笔 → 断言被受理、`LiveCheckpoints()` 与实际持久化条数一致、额度账目归零（无泄漏）。
2. **压测复跑**：同六档；断言 2048 档 0 丢点、低预算档丢点**全部**是 `cancelled_oldest`/`evicted_oldest`、**最新检查点必须被持久化**、`host_credits` 峰值回落无泄漏、审计通过。

## 5. 风险

动 `pipeline` 与 `pipelineHeldBytes`（actor/备菜并发路径）。缓解：只碰 `!started` 的队首作业、复用背压出队的既有扣减口径、等待方必须被唤醒、CPU 用例覆盖"取消后额度归零"。

---

## 6. 实现后复核（2026-10-01，子代理静态审阅）：**当前实现几乎无法生效，必须改设计**

已按 §2 实现（`Impl::CancelOldestPending` + `DiskPrefixCache` 透传 + 模型层接线），编译通过。但静态复核发现两个问题：

### 6.1 致命：取消窗口 ≈ 0（必须改成"允许取消已开工但尚未投盘者"）

- `kPipelineDepth = 2`：**连续受理 3 笔不 Reap 会被背压挡住**——第 3 笔在 `EnqueuePipeline` 里等队首完成并出队，所以实际在途 ≤2 笔，最早那笔**已被持久化**。
- `PrepLoop` 一取到队首就 `job->started = true`，且发生在上一笔 prep 完成之后；等到第 3 笔返回时，队首**必然已 started**。
- 我的实现里 `if (job->started) break;` ⇒ 于是 `CancelOldestPending` 基本恒返回 `false / v4_no_cancellable_pending`。
  ⇒ **"保最新"实际不会取消任何东西，实测的 host_budget 丢点仍会照旧发生。**

**改法（下一轮实施）**：给 `PrepJob` 加 `posted` 标记 = "已交给 actor 持久化"；取消条件从"`!started`"放宽为"**`!posted`**"，并做**协作式取消**：
- `PrepJob` 加 `std::atomic<bool> cancelled{false}`；
- `CancelOldestPending`：队首 `!posted` 时置 `cancelled=true`（并归还 `pipelineHeldBytes`）；`!started` 的仍可直接出队；
- `RunPrep` 在**投递给 actor 之前**检查 `cancelled`：已取消则**不投盘**，把 `result` 置 `finished/ok=false/error="v4_cancelled_oldest"` 后返回；
- `posted` 的置位必须在 `pipelineMutex` 下完成，并与取消检查互斥（保证"要么被取消、要么已投盘"，不存在中间态）。

### 6.2 次要：取消后的"可观测性"

被取消的作业目前被 `pipeline.erase()` 摘除，其 `CommitResult` 只有**当时正阻塞等待它的人**能看到 `v4_cancelled_oldest`；随后的读侧/收尾路径看不到（公开 API 没有 per-job 句柄）。
- 方案甲（推荐）：取消时**不摘除**，只标 `cancelled`，让 `ReapPending` 走到队首时按"已取消"上报失败并出队——这样"丢点"在读侧账本上可见、可审计。
- 方案乙：接受"只有直接等待方能观测"，但模型层必须持有并检查该 `CommitResult`，且必须打印可见日志。

**结论**：§2 的实现**保留但不足以达成"保最新"**；下一轮按 §6.1 改（这是把"最新必被持久化"真正做实的关键一步），并按 §6.2 甲案让丢点在读侧可见。

---

## 7. 真机复跑结论（2026-10-01，库 `32af6b12…`）：**取消路径在真实负载下不生效**

三档过载复跑（`run-keepnewest.log`，全部 exit=0）：

| 档 | 丢点 | 原因 | durable |
| --- | --- | --- | --- |
| interval=2048, C=1, host=512 MiB | 5 | **全部 `host_budget_no_victim`** | 17 |
| interval=512, C=8, host=512 MiB | 20 | **全部 `host_budget_no_victim`** | 68 |
| interval=256, C=8, host=128 MiB | 112 | **全部 `host_budget_no_victim`** | 8 |

**丢点数与改动前完全相同 ⇒ `CancelOldestPending` 一次都没找到牺牲者。**
根因：FIFO 深度 2，备菜线程很快把作业交给 actor，等预算真的不够时 FIFO 内作业**已全部 `posted`**；
按"不越过已投盘者"的保序约束就不能取消。

**真正已生效的缓解**只有默认预算 512→2048（目标负载实测 0 丢点）。丢点现在**可见且有归因**
（`host_budget_no_victim`），不静默退化。

### 下一步（要真正实现过载下"保最新"）

取消必须能作用于 **已投给 actor、但尚未写 COMMIT** 的作业：
- 给 `CommitResult`/投递句柄加 `cancelRequested`；
- actor 在**写 PREPARE/COMMIT 之前**检查该标记：已请求取消 ⇒ 放弃该笔、归还额度、把结果置
  `v4_cancelled_oldest`（读侧可见）；
- 与"posted"共用同一把锁/同一状态机，保证"要么取消、要么提交"，不存在已取消却落盘的中间态；
- 复跑同一三档，断言：丢点全部变成 `cancelled_oldest`，且**最新检查点必被持久化**。

---

## 8. `continue` 修复后真机仍无效 ⇒ 真正根因已定位（2026-10-01）

**决定性复跑（库 `d0ee542a…`，`run-continue.log`）**：三档丢点仍是 **5 / 20 / 112，全部
`host_budget_no_victim`**，durable 笔数 17 / 68 / 8 —— 与修复前**逐项相同**。

**根因（代码实证，不是猜测）**：模型层的调用条件写错了顺序。

- `qwen3_5_persistent.inc:1119-1126`：先 `admission = coordinator->TryAdmit(...)`；
- `src/utils/disk_prefix_write_coordinator.cpp:85 / :110`：**预算不足时 `TryAdmit` 返回
  `Admission::CapacityUnavailable`**（不是 Accepted）；
- 我加的取消块条件是 `hostBudgetExceeded && ... && admission == Admission::Accepted`
  （`qwen3_5_persistent.inc:1136-1138`）⇒ **预算一满，admission 就不是 Accepted，取消块根本不执行**；
- 随后 reason 三元表达式仍打印 `host_budget_no_victim`（因为 `cancelledOldest==false`），
  于是看起来像"找过牺牲者但没找到"，**实际是"压根没去找"**。

**正确改法（下一轮一次性实现）**：把"先取消、再重试准入"做成显式两步，而不是在准入成功后才取消：

1. 计算 `hostBudgetExceeded`（模型侧账本）；
2. 若 `hostBudgetExceeded || admission == CapacityUnavailable` ⇒ 调
   `store->CancelOldestPending(&freed, err)`；
3. **只要腾出了字节，就重新跑一次 `coordinator->TryAdmit(...)`**；
4. 重试仍不 Accepted ⇒ 丢最新，reason 区分三态：
   `cancelled_then_still_full`（腾了但还不够）/ `host_budget_no_victim`（确实没有可取消的）/
   `host_budget`（其他）。
5. 被取消的那一笔如果之前已经拿到票（`job.admitted`），必须 `Complete(Cancelled)` 归还额度。

**验收断言（真机）**：低预算档的丢点原因必须出现 `cancelled_then_still_full` 或
`host_budget_no_victim`（不再三者混为 `host_budget_no_victim`），且**最新检查点必须被持久化**；
CPU 侧补一条"TryAdmit 返回 CapacityUnavailable 时会先取消再重试准入"的用例。

---

## 9. 第三次真机验证（先取消→重试准入）：**仍为 0 次触发** ⇒ 结论：当前架构下该窗口≈0

**复跑（库 `72019c03…`，`run-retryadmit.log`）**：目标负载 2048/C=1/512MiB 仍 **5 次
`host_budget_no_victim`（durable 17）**；256/C=8/128MiB 仍 **112 次 `host_budget_no_victim`（durable 8）**
—— 与两次修复前**逐项相同**。

**至此三次尝试（posted → continue → 先取消+重试准入）都没有让取消在真机触发**，且 reason 一直是
`host_budget_no_victim`（即 `CancelOldestPending` 返回 false）。结合 actor 侧 `committing` 裁决，
可判定：**在当前"单 actor + FIFO 深度 2"的架构下，"最老未持久化作业可取消"的窗口实际≈0** ——
预算真正告急时，FIFO 里那唯一的一笔已经进入 `committing`（actor 开始写盘，不可逆），
而 `committing` 之前的那段（posted 之后、actor 认领之前）只有微秒级。

**因此"过载时丢最旧、保最新"在当前架构下无法靠"取消"实现。** 可选路线（需用户拍板）：
- **甲（改架构）**：把 FIFO 深度从 2 提高 + 让 actor 在**写第一条记录之前**留出一个显式的
  "可取消检查点"（例如先建好整批记录缓冲、再统一 append），从而把窗口从微秒扩到毫秒级；
  代价：改 actor 提交节奏，属并发关键路径重构，风险与工作量都明显更大。
- **乙（改策略，务实）**：承认"丢最新"是当前架构下的过载行为，但把它**说清楚并可从预算侧避免**：
  默认预算已是 2048 MiB（目标负载实测 **0 丢点**）；过载时丢点原因保持 `host_budget_no_victim`
  （**可见、可审计**，不伪装成功）。文档里把"过载时保最新"标为**未达成**。
- **丙（改准入顺序策略）**：在**受理侧**就避免"老的占住预算"——例如按"最新优先"的准入队列
  （老的先不入队/先淘汰），从根上不需要"事后取消"。属准入策略重构。

**当前状态必须如实表述**：目标负载靠默认预算 2048 达到 0 丢点；过载时**丢的是最新**，
且原因标注为 `host_budget_no_victim`。**用户要求的"过载时保最新"尚未实现。**
