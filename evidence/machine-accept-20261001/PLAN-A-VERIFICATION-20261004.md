# 方案 A 核对与执行记录（2026-10-04）

> **本文件性质**：只记录**已验证事实**（源码行号、实测输出、子代理逐行核对结论）。
> 凡"推断"一律显式标注；凡"未读到／未验证"一律列出，不得当作结论。
> 落盘原因：用户要求"**每次获取到有效数据都必须落盘**"——本会话此前把大量一手核对结论只写在
> `EXPERIENCE.md`（**项目根、不在 git 仓库内**）与聊天里，属违规，故补此报告并提交。

---

## 1. 四份（实为六份）只读子代理核对的结论

全部为**只读**核查（`read`/`grep`/`glob`/只读 bash），被试守则：禁写文件、禁编译、禁 kill、禁跑实机；每条结论必须给 `文件:行号`。

### 1.1 门③ 口径与小规模可判性（子代理 `51b784d4`）

| 问题 | 结论 | 证据 |
|---|---|---|
| 门③ 判定式与阈值 | `hit_ratio = cached/prompt_tokens`；`hit_ok = (cached>0) and (hit_ratio >= HIT_RATIO_MIN)`；`HIT_RATIO_MIN = 0.99` | `测试/ssd_random_seg_acceptance.py:588-589`、`:46`、汇总 `:731-736` |
| 是否有 token 规模硬校验 | **没有**。256000 只是默认值 | `:61-62`；全仓 `grep "final_tokens\s*[<>]"` 无命中 |
| "仅 --interval 256 下判门③"是注释还是强制 | 驱动里**只是注释/文档串**（无 `interval != 256` 断言）；**真正的强制在包装器** | 驱动 `:18`、`:733`；包装器 `run_one_session.sh`（本次改造前）`:38-51` |
| 重启重放取哪几条 | `B-final`（lane B 末轮，规模≈`--final-tokens`）与 `A-1`（`a-01.json`，长度由 `draw_len(rng)` 随机，**不依赖** final_tokens） | `:574-583`、`:558`、`:379-386`、`:463` |
| 压缩额度是否使命中虚低 | **不会**。pin/host 只管"写路径是否受理/取消"，**不参与已落盘检查点的重启恢复**；真正影响命中的只有 `--disk-gb` 过小导致的淘汰 | `ssd_write_acceptance.py:294/315-316/332-333`；`inc:699-708`、`inc:1570-1625`；淘汰自认 `:696-701`、`:779-781` |
| `cached = floor(all/interval)*interval` 是否代码公式 | **不是**。它只是**实测规律**（写在合同与经验里）；驱动直接采信接口返回的 `cached_tokens` | `ONE-RUN-CONTRACT.md:79`、`EXPERIENCE.md:433`；驱动 `:585` |
| 小规模可判性 | **有条件可行**：约束是 `interval=256`；99% 门槛需单请求 `all ≥ 25500`（all=8192→最坏 0.9688；16384→0.9844；25600→0.9900；32768→0.9922）；**95% 门槛下 `all ≥ 5100` 即可（8K 够）** | 算术＋实测锚点 `server-restart.log:129`（`cached=38912 need_recompute=1267 all=40179`）= `floor(40179/2048)*2048` |
| 未读到 | 历史上**从未**跑过 `interval=256 且 final_tokens<256000` 的组合 | — |

### 1.2 主#8（S4 逐窗导出＋keepalive）"日志无证据"归因（子代理 `4f3632a4`）

**结论：是"未埋日志/词被门控"，不是路径没触发 ⇒ 主#8 有实锤证据。**

- keepalive 实现：`src/models/qwen3_5_persistent.inc:1757-1775`，真正动作 `:1768 lease->pool->Pick(lease->ids)`（无条件执行）。
- `keepalive` 字面量**只出现在被 `FASTLLM_PREFIX_CACHE_CAPTURE_TRACE`（默认关）门控**的 trace 串：`:1386 "[PrefixCache][trace] stage=%s t_ms=%.1f\n"`，调用点 `:1764 keepalive_begin` / `:1775 keepalive_done`。
- **实锤**：`export_protected_bytes` 在 `server.log` 出现 **58 条、全为 `67108864`（64 MiB，非零）**；该值**唯一累加点**在 `:1772-1773`（keepalive Pick 循环内）⇒ **58 次检查点都做了整段加引用**。观测量打印在 `:2160`（`export-profile` 行）。
- `S4` 只存在于注释，**从不进任何 printf**；`window` 仅命中 2 行 `server.py` 的 "Model context window: 262144 tokens"。
- 逐窗：`SplitExportWindows` 是纯函数（`src/utils/disk_prefix_format_v4.cpp:151`），调用点 `inc:1691`，成功路径**没有任何窗口数日志**；要直接看窗口边界必须开 `FASTLLM_PREFIX_CACHE_CAPTURE_TRACE=1`。
- 二进制核对：`.so` sha256 = `8547964e…`，`strings` 含 `keepalive_begin/keepalive_done`、`pin window budget timeout`、`export_protected_bytes` ⇒ 跑的就是这份代码。

### 1.3 故障注入点全量盘点与缺口（子代理 `2c021ec2`）

- 现成 `FaultPoint` 共 **16 处（15 行）**，**全在 `src/utils/disk_prefix_cache.cpp`**：
  - v4 生产路径 9 处（`CommitBareLocked`，起 `:4057`）：`v4_data_write_before`(:4280)／`v4_data_synced`(:4419)／`v4_prepare_before`(:4433)／`v4_prepare_after`(:4439)／`v4_commit_before`(:4466)／`v4_commit_after`(:4473)／`v4_sqlite_commit_before`(:4497)／`v4_sqlite_commit_after`(:4499)／`v4_ack_before`(:4530)。
  - v3 遗留 7 处：`:957`（同一行两个名字）／`:1076`／`:1127`／`:1274`／`:1347`／`:1359`。
  - 命中即 `_exit(87)`（`:635-640`）；未定义 `FASTLLM_DISK_PREFIX_CACHE_TESTING` 时被条件编译消掉（`:637-639`）。
  - **`disk_prefix_write_coordinator.cpp` 与 `qwen3_5_persistent.inc` 内零注入点**。
- 另两个钩子：`FASTLLM_DISK_CACHE_READ_ERROR=EIO`（`:805-808`，v3 读对象入口抛异常，**只产 EIO**）；`FASTLLM_TEST_FAIL_RECORD_TYPE=metadata`（`disk_prefix_format_v4.cpp:772-780`，只拦 `kRecordMetadata`）。
- **四个缺口**：(a) v4 `OBJECT_BATCH` 记录已追加(:3647)但 `objects` 表行未提交(:3654-3664)**之间无埋点**（代码注释 `:4602-4603` 自认）；(d) **取消时无埋点**（`:2897`／`:3248`）；(e) **v4 Compact 无埋点**（v3 有）；(f) **读路径摘要不符无埋点**。
- 逐项可行性（纯 T0）：主#2＝**部分**（`evidence/tools/cancel_publish_probe.cpp` 用例[A] 已实测触发发布闸门）；主#5＝**部分**（缺"不得伪装落盘"断言）；主#6＝**不能**；主#7＝**不能**。

### 1.4 T0（CPU）用例覆盖与主项映射（子代理 `135a9e3c`）

| 主项 | T0 覆盖 | 关键证据 |
|---|---|---|
| 主#2 | **部分**（仅消费端/相邻） | `strictVerifyOffStillSafe:605-687`（断言 `:683/:684`，期望串 `v4_object_checksum`，破坏方式＝翻 payload 字节 `:666`）验的是**对象 payload 级**；`routeBParentBlockMissingFailsClosed:3034-3108`（`:3056-3058`／`:3105-3106`）是消费端；**毒检查点发布路径零覆盖** |
| 主#5 | **零覆盖** | 6 个测试文件 grep `withheld|publish_refused` 命中 **0**；实现 `cpp:3366-3373`、`:4405-4414` |
| 主#6 | **部分（仅端到端间接）** | `cancelOldestPendingFreesBudget:2091-2225`、`backpressureDoubleSubtractGuard:2611-2708`；**无断言命中"仍持 staged 的认领"分支** |
| 主#7 | **零覆盖** | grep `FlushObjects|preserve_flush` 只命中一条**注释**；实现 `:3274-3283`／`:3298` |
| 主#9 | **部分** | `cancelOldestPendingFreesBudget:2163-2179` 取消后三笔全可读 `missing==0`；局限见 `EXPERIENCE.md:381`"探针复现不出 T1b 丢字节" |
| 主#14 | **零覆盖** | grep `durable_checkpoints|expected_checkpoints` 命中 **0** |
| 主#13 | **部分** | `selfCheckManifest*:1881-1931`、`selfCheckFunctional*:1938-2001`；**"checkpoints 非空"零覆盖**，且无用例断言 `SELFCHECK: checkpoints=…`（`cpp:5854-5924`）；`SelfCheckManifest(details)` 返回 missing 总数、`SelfCheckFunctional(details)` 返回不合格数 |

**结论**：**仅靠现有 CPU 用例无法把这 7 条主项验完。**

### 1.5 四处断言的可观测面（子代理 `0acb2c88`）

| 断言 | 判定 | 说明 |
|---|---|---|
| 主#5 扣下≠已落盘 | **能** | `result->withheld` 是**死字段**（只写(cpp:3373)不读，且在私有 `Impl::CommitResult`(cpp:2517-2527)，头文件仅前向声明(h:163-164)）⇒ 不可用；**可用等价断言**＝`Profile()` 的 `publish_refused_checkpoints`(cpp:5599) **增** 且 `durable_checkpoints_cum`(cpp:5620) **不增** 且 `Checkpoints()` 缺席。⚠️`ReapCheckpoint` 把 `v4_publish_withheld` 当**良性**(cpp:2790-2791 一带) ⇒ reap 返回值看不到 |
| 主#14 expected==durable | durable 侧**能**；**expected 侧 store 级不可能** | expected 是模型侧 `std::atomic expectedCheckpoints`(inc:320，`++` 在 `:1794`)，只由 4 处 printf 输出(:1205/:2160/:2206/:2266)，**无 getter/公开 API**；`extract_verdict.py:261-265` 亦为解析日志，并注明"`v4-store-cum` 的 durable 是滞后快照，不能直接比 expected"(:259-260) |
| 主#13 unrestorable=0 且非空 | **能** | 四元组只在打印(cpp:5910-5912)，`SelfCheck()` 是 `void`(h:318)；**可用** `Checkpoints().size()>0`(h:337，cpp:5874) ＋ `SelfCheckFunctional(details)==0`(h:335) ＋ 逐条 `Load()`；⚠️打印的 `unrestorable = bad + functionalBad`，**不含 manifestMissing** |
| 主#2 毒检查点不得发布 | **能** | 公开 API 足够：`Checkpoints()`(h:337)／`LiveCheckpoints()`(h:221)／`ListCheckpoints()`(h:263)／`HasObject()`(h:315)，**不必解析 stderr**。⚠️**现成探针 `cancel_publish_probe.cpp` 用例[A] 判据偏弱**：`InvariantHolds = !published || missing==0`(:215) ⇒ `published=0` 时即使 `missing=1` 也 PASS，须**显式断言 `published==0`** |

另：`test/basic/*.cpp` 内**没有**现成 stdout 捕获手法（无 freopen/dup2）；捕 stdout 只能在 Python 侧子进程解析（如 `test/api/test_persistent_cache_drain.py:246`）。

### 1.6 两个测试闸门的实现前提（子代理 `7bcdc370`）

- **仓内没有任何"阻塞式/可控式"测试闸门**（全仓 grep `FAILPOINT_PAUSE|BLOCKING_FAILPOINT|FASTLLM_TEST_GATE|…` 命中 0）；现有 `condition_variable` 全是产品内部协调（`:2509 actorCv`／`:2568 pipelineCv`），无外部放行入口。
- `evidence/stress-overload-20261001/PATCH-cancel-in-actor.md:299-306` 的闸门是**文档提案（甲/乙/丙三案），未实现**（文档自述"未修改任何产品代码"）。
- 保字节**写盘**原语链：`:3269-3274` → `FlushObjects:3683` → `FlushObjectGroup:3627` → `AppendLiveRecord:2437` → `AppendRecordToFile`（`disk_prefix_format_v4.cpp:767`；`:798 open`／`:820-830 write 循环`／`:832 fdatasync`／`:809-817` 失败 `ftruncate` 回滚／首次建文件 `:850-854` 父目录 fsync）⇒ **write/fdatasync/fsync，无 pwrite**。
- `evidence/async-commit-20260930/libinject-io.so`＋`p1-syscall-failpoints.sh`（`INJECT_FN/ERRNO/SKIP/PATH`）**机制上能**打到保字节写盘（按路径含 `control.log`＋第 N 次匹配），**但现有夹具全是 store 级/服务级，没有驱动 cache 级取消→actor 保字节**，且靠计数校准、确定性弱。
- 构建：`CMakeLists.txt:775` **已定义** `FASTLLM_DISK_PREFIX_CACHE_TESTING=1`（`disk_prefix_store_test`，`:766`）⇒ `#ifdef` 下的代码会编进该 target；**新增测试源文件必须改 CMakeLists，只在现有 `test/basic/test_disk_prefix_store_v4.cpp` 内加用例则不用**；`evidence/tools/cancel_publish_probe.build.sh:15` **缺**该宏；`p1-syscall-failpoints.sh` 链接的是 `disk_prefix_store_test.dir` 的**已编译 .o** ⇒ 改源码后必须先重建该 target。

---

## 2. 方案 A 的执行实测（2026-10-04）

### 2.1 a：D5 守卫分层 —— ✅ 完成并实测

改动：`evidence/tools/run_one_session.sh`（原"非 T2 口径一律 NOT-FOR-GATE3" → **三档**）：

| 参数 | 判定 | 实测 |
|---|---|---|
| `256000 256 128 16 3` | `T2` | ✅ |
| `40000 256 16 6 3` | `PRE-T2-PROBE` | ✅ |
| `32000 256 16 6 3` | `PRE-T2-PROBE` | ✅ |
| `40000 2048 16 6 3` | `GATE3-UNAVAILABLE` | ✅ |

`bash -n` 通过；实测脚本 4/4 与期望一致。

### 2.2 b1：**阻塞闸门 —— 已删除**（前提错）

原计划在 actor"认领前"（`disk_prefix_cache.cpp:3237` 一带）加按 key 阻塞的闸门验主#6。**执行中核对发现前提错误**：认领点之前 `job->staged` 已被 move 进 `objects` 并清空（`:3222`、`:3270`）⇒ 该处 `preserveOnly = !job->staged.empty()` **恒为 false** ⇒ 闸门**创造不出**保字节条件。**已删除**（`grep ClaimGate` 残留 0），并把"为什么删"写进源码注释；`include/utils/disk_prefix_cache.h` 的两处声明一并删除。

### 2.3 b2：保字节写盘失败注入 —— ✅ 在位（编译通过）

`disk_prefix_cache.cpp` 保字节分支新增 `TESTING`-only 触发点：env `FASTLLM_DISK_CACHE_FAIL_PRESERVE_FLUSH` 存在时把本次 `FlushObjects` 判为失败，并走**同一条**真实失败分支（计数 `++preserveFlushFailures`、打印 `PRESERVE-FLUSH-FAILED`、错误串 `v4_preserve_flush_failed` 均不变）。
**但它是否用得上，取决于 §4 的未决项。**

### 2.4 编译与铁律③核对

`make -j36 disk_prefix_store_test` **rc=0、`error:` 0**，且日志确认**确实重编**了 `src/utils/disk_prefix_cache.cpp.o` 与 `test/basic/test_disk_prefix_store_v4.cpp.o`。

---

## 3. 主项状态与可验性矩阵（截至本报告）

| 主项 | 已有数据 | 能否验证 | 依赖 |
|---|---|---|---|
| #1 零丢点 | ✅ T1 #5（合同①=true，全 lane `skip=0`） | — | — |
| #9 取消保字节 | ✅ 实机正面（`v4 cancel: … checkpoint will still be published`，`cancelled_total=1`）＋ T0 `[C]` | — | — |
| #8 S4 逐窗＋keepalive | ✅ 实机（`export_protected_bytes` 58×64 MiB 非零） | — | 逐窗边界需开 trace |
| #14 expected==durable | ✅ T1 #5（58==58）；⚠️store 快照 56/58/2 in-flight | T0 **不可能**（无 API） | 只能实机 |
| #10 门③ 重启命中 | 仅 T1（interval=2048）正面证据 | ✅ **可**：小规模＋`interval=256` | **GPU** |
| #11 输出 H/M 一致 | ❌ | ✅ 可（AB 阶段） | GPU |
| #12 链式恢复字节一致 | ❌ | ✅ 可（`routeb_probe`，CPU） | GPU 跑后 CPU 补 |
| #13 门⑦"非空" | ❌（现有数据是 `checkpoints=0` 的空头） | ✅ **可**，且**不需新代码** | 写 1 个用例（T0） |
| #2 毒检查点不发布 | ❌ | ✅ **可**，且**不需新代码** | 写 1 个用例（显式断 `published==0`） |
| #5 扣下≠已落盘 | ❌ | ✅ **可**，且**不需新代码** | 写 1 个用例（Profile 计数） |
| #4 S1 adopt 回退 | ❌ | 未核 | 模型侧小规模 GPU |
| **#6 actor 认领"仍持 staged"** | ❌ | ❌ **当前不可验** | 见 §4 |
| **#7 保字节失败不被吞** | ❌ | ❌ **当前不可验** | 见 §4 |
| #15 256K | ❌ | 最后 | 主项全过后、只许一次 |

---

## 4. 未决项（**未验证，不得当结论**）

1. **主#6/#7 的保字节分支（`preserveOnly`，`cpp:3295`）在当前代码下是否可达？**
   已核：三个出队点丢的都是**已完成**作业 —— `prune-finished-head`(`:2759`，仅在 `head->result->finished` 时丢)、`reap-pending`(`:2790`，先 `WaitResult`)、`enqueue-backpressure`(`:2829`，先 `WaitResult`) ⇒ `PreserveBeforeDropLocked` 在 `:2752`（`staged.empty() && objects.empty()`）**早返回**。此与代码自注一致（`:3240-3244`："1d 之后 `cancelled` 已无人写入 ⇒ 旧分支成了死代码"）。
   **尚未核对**：另两个 `SubmitPrepared` 调用点（`:3033`／`:3085`）是否构成"**备菜阶段失败后仍把作业交给 actor**"的可达路径。
   ⇒ 结论二选一：**(i) 可达** ⇒ 在那里加 `TESTING`-only 失败注入（b2 正好配套）；**(ii) 不可达** ⇒ **如实标注"主#6/#7 在当前设计中不可达（属历史缺陷防护，已被 1d『取消不再丢弃作业』从源头消除）"**，不为它们造测试。
2. **主#4** 的模型侧路径可达性未核。
3. **A 的 c/d 已缩水**：原"四个闸门/断言"中，b1 已删、b2 待定；**主#2/#5/#13 三项不需要任何新基础设施**，只需写 3 个 CPU 用例。

---

## 5. 引用到的关键行号索引（便于复核）

- 驱动/包装器：`测试/ssd_random_seg_acceptance.py:18/46/61-62/379-386/463/558/574-583/585/588-589/731-736/733/775-781`；`evidence/tools/run_one_session.sh`（a 改造处）。
- 产品：`src/utils/disk_prefix_cache.cpp:635-640/805-808/2437/2517-2527/2750-2752/2759/2790/2806-2840/2829/2843-2845/2897/3033/3085/3237/3240-3245/3248/3269-3274/3275-3283/3295/3298/3627/3647/3654-3664/3683/4057/4280/4405/4414-4415/4419/4433/4439/4466/4473/4497/4499/4530/4533/4602-4603/5536-5537/5556-5558/5599-5602/5620/5854/5874/5910-5912/5917`；`src/utils/disk_prefix_format_v4.cpp:151/767/772-780/798/809-817/820-830/832/850-854`；`src/models/qwen3_5_persistent.inc:320/1691/1757-1775/1764/1768/1772-1773/1794/2160`。
- 头文件：`include/utils/disk_prefix_cache.h:163-164/221/245/263/315/318/335/337`。
- 测试：`test/basic/test_disk_prefix_store_v4.cpp:605-687/666/683-684/896-947/1746-1777/1881-1931/1938-2001/2091-2225/2375-2548/2611-2708/3034-3108/3394-3454`；`test_disk_prefix_hostlimit.cpp:398-462/470-519`。
- 构建：`CMakeLists.txt:766/775`。
- 证据工具：`evidence/tools/cancel_publish_probe.cpp:186-190/203-215/261-294`；`evidence/tools/extract_verdict.py:259-265`；`evidence/async-commit-20260930/inject-io.c:1-5/40-74`；`evidence/closeout-faults-20260930/tools/p1-syscall-failpoints.sh:19/36-48/60-66/127/161`；`evidence/stress-overload-20261001/PATCH-cancel-in-actor.md:299-306`。
