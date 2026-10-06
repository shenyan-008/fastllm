# 真机 r12「零进展挂起」根因分析（只读分析报告，未修改任何文件）

- 分析对象：`random-seg-r12`（提交 `76f18261` B4 首次上真机）
- 分析方式：**只读**（read/grep/ls/stat/git show）；未改文件、未编译、未启停进程、未碰 GPU、未创建临时文件
- 结论强度：**根因未证实**（无栈、无 core）；下面每条都区分「已验证 / 推断」

---

## ① 结论

**根因：未证实。** 没有任何已证实的、能在这份代码里无限阻塞的路径落在 B4 上。但可以**排除**「B4 的 pin 等待把请求线程锁死」这一最直白假设，并给出一个**新的、证据更强的最可疑点**。

分层结论：

| # | 结论 | 状态 |
|---|---|---|
| C1 | 卡死点位于「**票已受理 → 首个检查点入队**」之间；`Capture()` 已进入（票 `1:2048` 被受理）但**没有走到 `enqueue` 打印**，随后 326 秒零进展，直到进程被杀 | **已验证**（票 + 日志缺失 + 时长算术吻合） |
| C2 | B4 的 pin 等待路径**不可能**造成 4 分钟挂起：deadline 硬上限 2000 ms，超限必打印 `write_skipped ... reason=gpu_pin_budget`，而 `write_skipped` 计数 = 0 | **已验证（读码 + 日志计数）** |
| C3 | B4 的等待**不在任何外层锁内**（`Capture` 调用点不持模型全局锁），不存在「持锁睡 2 秒阻塞写侧」的锁序问题；`notify_all` 是否持 `mutex` **也不构成丢唤醒**（`wait_for` 不依赖通知） | **已验证（读码）** |
| C4 | 挂起最可疑的新对象是 **NCCL 提交 rendezvous 的忙等/spin**（`NcclSubmitRendezvous::Wait`，每 rank 2048 次 `pause` 自旋 + 5 分钟超时）——它是唯一「高 CPU + GPU 0% + 无日志」的天然候选，且**与 B4 无关** | **推断（未证实）**，见 ④ |
| C5 | 376% CPU 可解释为：TP 各 rank 的 host 线程在 rendezvous 自旋 / MultiCUDA dedicated worker 的空闲自旋上限 `1<<18` 次；**不是** B4 等待（B4 等待是睡眠，不烧 CPU） | **推断**，见 ⑤ |

**建议的下一步定性顺序**：先开 `FASTLLM_PREFIX_CACHE_PIN_DEFER_MS=0` 复跑（判 B4 是否相关，成本 1 次起服）；同时准备好 `gdb -p`/`/proc/<pid>/task/*/stack` 抓栈（本次 gdb 不可用是最大缺口）。

---

## ② 逐条证据（文件:行号 / 日志行）

### 2.1 现场事实（已验证）

| 事实 | 出处 |
|---|---|
| 服务就绪 `11:29:25`；lane A 于 `11:29:27` 发 **16 条串行请求，第一条就没回**（之后 4 分钟无新行） | `evidence/machine-accept-20261001/one-session-r12/random-seg-r12-main.log:2-4` |
| 客户端 `send()` 超时 = 3600 s ⇒ 「第一条不回」＝客户端傻等，不是它自己的问题 | `测试/ssd_random_seg_acceptance.py:153` |
| `server.log` 末行前最后一条业务日志 = `[NVFP4 prefill cuBLAS] GPU 4: ... rows=2048 N=5120 K=25600`，之后只有 `Shutting down` | `build-rewrite/.../random-seg-r12/server.log:128-130` |
| `server.log` mtime = `11:34:57.639`，即从 `11:29:27` 起 **330 秒零写入**；`hit-monitor.jsonl` 最后一次写 = `11:29:28.406` | `stat` 实测（server.log mtime=2026-10-02 11:34:57.639080353） |
| `grep -c write_skipped server.log` = **0** | 实测 |
| 全轮**零业务输出**：`PrefixCache] enqueue`=0、`snapshot recorded`=0、`Long Prefill`=0、`Decode`=0、`ssd-watermark`=0、`export-profile`=0、`v4-durable`=0 | 对 `server.log` 的分项 `grep -c` 实测 |
| 缓存目录在服务就绪后**再无任何写入**（`catalog.sqlite3*`/`control.log`/`.append` 全部停在 11:29:27.6） | `find -newermt` 实测 |
| 命中监控汇总：`requests_total=0`、`wall_seconds=447.5`、`lanes={}` ⇒ 整轮 0 请求完成 | `random-seg-r12/hit-monitor-summary.json:2-25` |
| 收尾状态：`state=failed`、`failure_reason=RemoteDisconnected` | `random-seg-r12/state.json:4,11` |

### 2.2 「票已受理但没入队」——定位卡死区间的决定性证据（已验证）

`server.log:131`（关停时才打印）：

```
[Prefix Write] lease_timeout: ticket=1:2048 held_ms=328352 bytes=121372672 idle_ms=328352 lease_expired_total=1.
```

- 该行的打印点是 `src/utils/disk_prefix_write_coordinator.cpp:465`（`ExpireLeaseLocked`），**只在租约被看门狗回收时打印**。
- 该租约的 TTL = `kLeaseTimeoutDefaultMs = 300000`（`src/utils/disk_prefix_write_coordinator.cpp:39`），看门狗周期扫描（`:400 LeaseLoop`），判据是 `now - lastProgress >= TTL`（`:417-420`）。
- 算术：`11:34:57.6 − 328.352 s ≈ 11:29:29.3` ⇒ 这张票是 **11:29:29 左右**被受理的（与「服务就绪 11:29:25 / lane A 11:29:27 / 客户端 11:29:28 开始等」完全吻合）；`idle_ms == held_ms` ⇒ **受理之后它一次都没被推进过**。
- 票的受理点只有一处：`Capture()` 里的 `coordinator->TryAdmit(...)`（`src/models/qwen3_5_persistent.inc:1383-1388`）。⇒ **`Capture()` 确实被调用了**。
- 但 `Capture()` 的入队打印在 `src/models/qwen3_5_persistent.inc:1552`（`printf("[PrefixCache] enqueue: ...")`），该行 **0 次**；票的归还点（`ticketGuard` 析构 `:1366-1375`）如果走到也会打 `write_skipped`/`capture skipped`，也是 **0 次**。
- ⇒ `Capture()` 在 **`:1383` 受理之后、`:1552` 入队之前**卡住，并且一直卡到进程被杀。这一段内的可阻塞点只有：预算判定分支（`:1448-1470`，任何一支都会 `++skipped` + 打印，未发生）、pin 循环（`:1487-1522`，上限 2 s，见 2.3）、`recordRank`（`:1534-1546`，即 `RunWithCaller`，见 2.5）。

**旁证（B4 在 r12 从未触发过）**：若 pin 等待曾超时，就会有 `write_skipped`（计数 0），且诊断计数 `defer_waits/defer_timeouts` 也无从体现；`PinDeferMs()` 默认 2000 ms（`:110-118`），且 r12 manifest 未覆盖该 env（`:env_overrides` 只有 15 项，无 `FASTLLM_PREFIX_CACHE_PIN_DEFER_MS`）。

### 2.3 B4 等待路径本身不可能造成挂起（已验证）

- `src/models/qwen3_5_persistent.inc:1487-1522`：`deadline = started + 2000ms`（`:1500`），循环条件 `while (!pinFits && now < deadline)`（`:1502`），`wait_for(pinLock, 5ms)`（`:1503`）。**硬上限 2 s**。
- 走完仍不够 ⇒ `:1516-1522` 必打印 `write_skipped ... reason=gpu_pin_budget`（`:1517`）——日志计数 0，说明该分支从未执行。
- ⇒ 与现象「4 分钟挂起 + 0 丢点」**不相容**。

### 2.4 B4 的锁与通知：无死锁、无丢唤醒（已验证）

逐条走锁：

1. **`Capture` 的 pin 阶段不在模型全局锁内**。调用点 `src/models/qwen3_5.cpp:10418-10419` 位于 `{ std::lock_guard<std::mutex> guard(Qwen35LinearPrefixSnapshotsMutex()); ... }` 作用域**之外**（`:10359-10416` 是那个作用域），代码注释也写明「全局锁已释放」（`:10417`）。⇒ B4 的注释「本 pin 阶段不持有外层锁」**成立**。
2. **谁持有 `mutex`**：pin 阶段先取 `std::unique_lock<std::mutex> pinLock(mutex)`（`:1490`），`wait_for` 会释放它、返回时重新持有，作用域结束（`:1522`）释放。
3. **通知方**：worker 清理处 `:2078`、`D2CopyIntoSlot` 每批拷完处 `:2138`，两处都在 `std::lock_guard<std::mutex> lock(mutex)`（`:2076` / `:2136`）之内调用 `pinReleased.notify_all()`。
4. **结论**：即使通知方**不**持 `mutex`，`condition_variable::wait_for` 也不依赖通知——它靠自身 5 ms 超时 + 外层 `now < deadline` 兜底，**不存在丢唤醒导致的永久挂起**。通知持锁只是「更规范」，不是正确性前提。
5. 唯一理论风险：`recordRank`（见 2.5）在外部阻塞时，B4 的 `wait_for` 会占住**已释放 mutex**，因此也**不会**阻塞 `Capture`/`D2CopyIntoSlot`。⇒ **B4 与记录里的其它路径不存在锁序环**。

### 2.5 其它高危点逐条排查（含「是否成环」判定）

| 高危点 | 代码位置 | 是否存在「自旋/忙等/依赖对方先完成」的环 | 判定 |
|---|---|---|---|
| lane worker ↔ 唯一 store actor / pipeline | `Work()` 取活 `:2050-2056`；Export `:1654-1672` 提交重试（`PumpCopy` + `if Pending()==0 break` + `1ms sleep`，上限 4096 次）；取回段 `:1675-1712`（`TakeOrderedChunk(...,5)` 外层 `for(;;)` + `Check(Failed)`） | 提交重试有 1 ms 让位、有 `Pending()==0` 立即失败出口，**没有自旋环**；取回段在「既没拿到块、也没置 failed_」时会以 5 ms 超时轮询（`:1705-1711`），**这是 CPU 可热点但不会永久挂**（超时后 `Failed()` 若为真会抛异常走 catch）。store 侧备菜 FIFO 深度 2 的背压是「等队首完成」（`include/utils/disk_prefix_write_coordinator.h` 注释 + `disk_prefix_cache.cpp:2288-2310`），与 lane 是**同线程串行**，不成环 | 无环（推断） |
| `Export` 的 `ssd_d2_submit` 有界重试 | `:1654-1672` | 上限 4096 次 + 每次 `PumpCopy` + 1 ms `sleep_for` ⇒ 有界、且让出 CPU | 无环，已排除 |
| `Wait()/Stop()` 与新等待的交互 | `Wait()` `:1143-1177`；`Stop()` `:1110-1130` | `Wait()` 在 `mutex` 下 `changed.wait_until(deadline)`（`:1164`），超时会打印 `drain timeout`（`:1166`）——日志里**没有** `drain timeout`，说明 `Wait()` 要么没被调用、要么也被卡在别处。`Stop()` 先 `stopping=true` 再 `notify_all` 再 `join` 全部 worker（`:1111-1114`）：若某 worker 正卡在 Export 里，`Stop()` 会永久等它 ⇒ **这是一个真实的「等对方先完成」点**（`:1113`），但它是**后果**不是原因 | 可能存在，但是下游 |
| `recordRank`（`RunWithCaller`） | `.inc:1534-1546`；实现 `include/utils/persistent_worker_group.h:70-111` | `RunWithCaller` 先 `submitMutex`，再 `cv.notify_all()`，然后**在调用线程上执行 rank 0**，最后 `doneCv.wait`（`:102`）等 `finishedCount >= activeCount`。若某个 TP worker 线程已经卡死/被别的任务占住，**这里会永久等待**（无超时）。⇒ **这是 `Capture` 内唯一「无超时等待别的线程」的点**，正好落在 2.2 定位的区间内 | **最可疑的阻塞点**（未证实） |

### 2.6 「读侧」也被卡住的旁证（已验证）

- `tryRestorePrefixCache`（`src/models/qwen3_5.cpp:23205`）→ `PreparePersistentPrefixCache` → `Qwen35PersistentCache::Prepare`（`.inc:2146`）→ `store->CheckpointLengths/ListCheckpoints`（`:2170-2176`）。
- 它的调用点在调度主循环内（`qwen3_5.cpp:24039-24041`），该循环持有 `dictLocker`（`:23790` 取，`:24208` 才 `unlock`；`:23960-24042` 区间内无 `unlock`）。⇒ 若 `Prepare`/`Capture` 卡住，**`dictLocker` 一直被占**，其它请求（含 lane A 第 2 条起）也会一并停摆——与「16 条一条都没回」一致（推断）。
- 但 `Prepare` 的 `store->CheckpointLengths/ListCheckpoints` **不在** `mutex` 内，`Capture` 的 pin 阶段也不在 `dictLocker` 之外……**注意**：`Capture` 由 `AddResponseContext`（持 `dictLocker`）经 `OnResponseContextCreated → TryRecordPagedPrefixCacheExtra` 调用时，是**持 `dictLocker`** 的（`basellm.cpp:3283`、`:3268` 处 `dictLocker` 未释放）。⇒ 存在「`dictLocker` → 持久缓存 `mutex`」的锁序；但 B4 的等待会释放 `mutex`，所以**不构成环**。

### 2.7 r11 基线对照（已验证，用于证「正常时序」）

`build-rewrite/ssd-throughput-v4/random-seg-20261002h/random-seg-r11/server.log:127-133`：`CACHE-MISS` → `[NVFP4 prefill cuBLAS]` → `[PrefixCache] enqueue: tokens=2048 checkpoint=yes issued=2048 lane=3 snap_mb=115.75` → `snapshot recorded` → `Long Prefill (2048/9034, 22%)`。

r12 在**同一个 cuBLAS 行之后立刻断掉**，缺的正是 `enqueue` 及之后全部行。r11 用的是 B4 之前的代码（B4 提交于 11:24，r11 跑在更早），且 r11 明知有 58 次 `gpu_pin_budget` 丢点仍**能正常完成每个请求**——这是「B4 前后行为差异」的唯一对照，但**不足以证明因果**（r11/r12 的 KV 池规模、预算、负载都不同：r11 `KV limit=249216`，r12 `817024`）。

---

## ③ 最小修复建议（排序 + 理由/影响面/验证）

> 说明：以下均为**建议**，本次分析**未执行任何修改**。按「先证伪、再修、最后回归」排序。

### 建议 1（先做，成本最低，**判 B4 是否相关**）：加一次 `FASTLLM_PREFIX_CACHE_PIN_DEFER_MS=0` 的对照起服

- **做什么**：只改 env，不改代码（B4 已内置 `0 = 关闭`，`.inc:110-118`）。
- **理由**：这是唯一能把「B4 与挂起」因果一刀切开的低成本实验；同时满足「热路径新机制必须有旧行为对照」的纪律。
- **影响面**：无代码/格式变更；回到 r11 的「立即丢弃」语义（会重新出现 `gpu_pin_budget` 丢点，但**不会挂**）。
- **验证**：lane A 第一条是否在 N 秒内返回；`enqueue` 是否出现；`write_skipped` 是否按预期出现（这时应该**有**丢点）。
- **判决**：若 `PIN_DEFER_MS=0` 仍挂 ⇒ **B4 无罪**，直接转 建议 3；若恢复正常 ⇒ B4 高度相关，转 建议 2/4。

### 建议 2（若建议 1 指向 B4）：把 B4 的等待改成「不持锁的有界轮询 + 明确让出」

- **做什么**：`wait_for(pinLock, 5ms)` 改为「解锁 → `sleep_for(1ms)` → 重新加锁读账本」的短超时轮询；`notify` 语义可保留但不作为正确性依赖。
- **理由**：语义等价（仍是有界 defer），但彻底消除「与 `mutex` 相关的任何锁序/持锁疑问」，且 1 ms `sleep_for` 明确让出 CPU（当前 5 ms `wait_for` 在有通知风暴时会被反复唤醒）。
- **影响面**：仅 `.inc` pin 检查一处；不动磁盘格式/接口。
- **验证**：CPU 单测（pin 账本）+ 真机跑一次 lane A；重点看 `pinDeferTimeouts` 是否如预期。
- **注意**：**不要**把它当根因修复——按 C2，B4 本来就不可能造成 4 分钟挂起。

### 建议 3（无论 B4 是否相关都该做，**直指 C4/C5**）：定位并修掉真正的自旋点

按嫌疑度排序定位：

1. **`NcclSubmitRendezvous::Wait`**（`include/devices/multicuda/ncclsubmitrendezvous.h:55-65`）：每 rank 2048 次 `__builtin_ia32_pause()` 自旋，然后才落到 5 分钟 CV 等待。若 TP 各 rank 在 prefill 的 allreduce 提交点没能凑齐，就会「高 CPU 自旋 + GPU 0% + 无日志」。**验证方式**：下一次挂起时 `cat /proc/<pid>/task/*/stat` 看哪些线程在 R 态 + `perf top -p <pid>` 或 `gdb -p <pid> -batch -ex 'thread apply all bt'`（本次 gdb 不可用是最大缺口）。
2. **MultiCUDA dedicated worker 空闲自旋**（`src/devices/multicuda/multicudadevice.cpp:74-77`，默认 `1<<18 = 262144` 次）：每个 worker 空闲时会烧一段 CPU 才睡。4 个 rank worker ⇒ 与 376% 量级吻合。**验证方式**：`FASTLLM_MULTICUDA_WORKER_SPIN_ITERS=0` 复跑，看 CPU 是否掉下来。
3. **`Export` 取回段的 5 ms 轮询**（`.inc:1705-1711`）与 **hash pool 取回**（`disk_prefix_write_coordinator.cpp:681-700` 的 `wait_until`）：这两处是「有超时的轮询」，会烧少量 CPU，但不会永久挂。

### 建议 4（若抓不到栈、又必须立刻止损）：回退 B4

- **做什么**：`git revert 76f18261`（或 `PIN_DEFER_MS=0` 的等价效果，见建议 1）。
- **理由**：B4 是「首次上真机的热路径新机制」，r12 是它第一次跑；在无栈的情况下，用回退换一次可复现的基线是合理的止损。
- **影响面**：写路径回到「立即丢弃」，r11 已知的 58 次 `gpu_pin_budget` 丢点会回来（**判据①零丢点不达标**），但服务可用。
- **验证**：与 r11 的 `enqueue/export-profile/ssd-watermark` 行逐项对照是否恢复。
- **注意**：**不建议**把「回退」当成根因结论对外汇报；它只是止损。

### 建议 5（防再犯）：热路径新机制首次上真机必须「可对照 + 可抓栈」

- 真机跑前把 `gdb`/`eu-stack`/`perf` 可用性列为前置检查项（本次 gdb 不可用直接导致「未证实」）。
- 任何落在 `Capture`/`Export`/pin/D2 这类热路径的机制，跑前先确认有 `env=0` 的旧行为开关（B4 已有）。

---

## ④ 为什么 CPU 是 376% 而不是 0%（最可能烧 CPU 的自旋点）

**先说反面结论（已验证）**：B4 的等待是 `condition_variable::wait_for`，进程在睡眠时**不烧 CPU**。所以 376% 必然来自别处。

按「高 CPU + GPU 0% + 无日志」的形态，最可能的自旋点排序：

1. **NCCL 提交 rendezvous 自旋**（`ncclsubmitrendezvous.h:55-65`）：TP=4（`CUDA_VISIBLE_DEVICES=5,6,7,8,9`，`qwen3_5.cpp` 侧 `threadTpPreparedDevices` 4 rank），每个 rank 一条 host 线程；若各 rank 在 allreduce 提交边界没凑齐，落在 `Wait` 里的线程就先 `pause` 自旋 2048 次、再 `cv.wait_for(5 分钟)`。**自旋期间 = 100% CPU/线程**，4 条 ≈ 400%（与 376% 量级一致）。**这是最符合观测的候选。**
2. **MultiCUDA dedicated worker 空闲自旋**（`multicudadevice.cpp:74-77` `1<<18` 次 + `:168` 分支）：worker 空闲时先自旋再睡；4 个 rank ⇒ 最多 4 核。**同样量级吻合**，且「GPU 0%」正说明它们没活干、正在空闲自旋。
3. `Capture` 被 TP worker 占住而卡在 `RunWithCaller` 的 `doneCv.wait`（`persistent_worker_group.h:100-110`）：线程在睡，**不烧 CPU**；但它会解释「为什么 `Capture` 停在 `enqueue` 之前」。
4. `Export` 取回段 5 ms 轮询（`.inc:1705-1711`）：会烧 CPU，但要走到 Export 才会有——而 r12 **没有任何 Export 日志**，故可排除。

**结论**：376% 与「4 条 TP rank 线程在 rendezvous 提交点自旋、同时没有任何 rank 推进 GPU 工作」最自洽；**与 B4 无直接关系**（B4 不产生自旋）。此项**未证实**，需要栈/`perf` 才能定论。

---

## ⑤ 「零进展挂起」的可观测判据（看门狗可落地）

`evidence/tools/stop_on_trigger.sh` 已于 r12 之后加入第三触发（stall），默认 `STALL_SECS=180`，判据是「服务就绪 + 进程存活 + server.log 连续 N 秒零增长 + GPU5-9 空闲」。**这个实现方向是对的**，建议按 r12 实测把参数与判据钉死如下：

### 判据（全部满足才判「零进展挂起」）

1. **已就绪**：驱动日志出现 `服务就绪`（本报告用 `one-session-r12/random-seg-r12-main.log:2`）**且**已出现至少一条业务请求（避免把加载/预热期误判）。
2. **零进展**：被监控的 `server.log` 在 `N` 秒内 **`bytes` 与 `lines` 双双不变**（r12 实测 330 s 不变）。
3. **进程还在烧 CPU**：`ps -p <server_pid> -o %cpu` **持续 > 100%**（r12 实测 376%）——这一条把「正常排空/审计期的安静」区分开（审计期 CPU 不高）。
4. **GPU 空闲**：`nvidia-smi --query-gpu=index,utilization.gpu --format=csv` 对 5–9 **全部 = 0%**（r12 实测 GPU5–8 = 0%，显存仍 14.4 GB 未被释放）。
5. **没丢点**：`grep -c write_skipped server.log` = 0（这条用来区分「注定失败」与「零进展」，r12 = 0）。
6. **仍存活**：`kill -0 <server_pid>` 成功（排除正常退出/崩溃）。

### 建议 N 值

- **N = 120 秒**（比现在的 180 s 更早止损）：依据是 r11 正常时序里，第一个检查点从 `enqueue` 到 `export-profile` 是 **849 ms**（`random-seg-20261002h/random-seg-r11/server.log:133`），lane A 单条最多约 10 s 级；120 s 是正常值的 **10 倍以上**，误报概率极低，又能省下 r12 白烧的约 210 秒。
- 保守场景（长上下文首条 prefill 可能几十秒）可用 **N = 180 s**；若判据 3/4/5 同时成立，可再收紧到 90 s。

### 触发动作

立即对**自有 PID 树**发 SIGTERM（`stop_on_trigger.sh` 已实现，不使用 SIGKILL、不使用 `pgrep -f`），并写 `STOP-REPORT`，内容至少含：命中判据、`server.log` 最后 5 行、`%cpu`、各 GPU 利用率、`write_skipped` 计数。

---

## ⑥ 我未能查证的部分（如实）

1. **没有线程栈**（gdb 不可用，未抓到 core）⇒ 上表中所有「卡在哪一行」都是**由日志缺失区间反推**，不是直接观测。
2. **没有 `/proc/<pid>/task/*/wchan` 或 `perf` 数据**（当时未采集）⇒ ④ 的「rendezvous 自旋」是**推断**，不是结论。
3. **无法排除**「CUDA/NCCL 驱动层卡住」（例如某次 `ncclAllReduce` 提交后永不返回）、「kernel 卡在 GPU 上」（但 GPU 利用率 0% 使这一假设较弱）、「外部 SIGSTOP」。
4. **未逐份复核 r8/r9/r10** 的历史 server.log 以判断「NCCL rendezvous 是否曾出现过 5 分钟超时告警」——若要走 ④，这是下一步该做的对照。
5. **未验证** r12 运行的 `.so` 与 `76f18261` 的绑定关系（manifest 只给了 `library_sha256=3410b6d9...` 与 `git_head=07d02b73`）。按 commit 顺序推断该库**包含** B4，但没有做反汇编/符号级确认。
6. `Capture` 与 `dictLocker` 的锁序在两条不同调用路径上（`basellm.cpp:3283` 持锁 vs `qwen3_5.cpp:10419` 不持锁）我只做了**静态**梳理，**未做**形式化的锁序证明。

---

**本次动作声明**：消息类型=分析报告；动作=只读读取日志/源码/git 历史并写本报告；批准来源=上级代理任务书（只读故障分析）；证据=上文逐条 `文件:行号`/日志行；查证=所有行号与日志计数均由本机 `grep`/`read`/`stat` 实测；需求=定位 r12 挂起根因并给出最小修复建议且不改代码。
**未修改任何产品代码/配置/数据；唯一写入是本报告文件**：`evidence/machine-accept-20261001/R12-HANG-ANALYSIS.md`。
