# 阶段1 报告：D5 的 5 个 T0 判据（主#2／#5／#13／#6／#7）

> **收录标准**（用户明令「禁止落盘猜测、无可靠依据等」）：只写有来源的事实（源码行号／实测输出／
> 日志原文）；推断显式标注；未覆盖处如实列为"覆盖边界"。

## 1. 目的与改动

- **目的**：把主#2／#5／#13／#6／#7 从"T0 零覆盖或仅相邻"（子代理 `135a9e3c` 的清点结论）变成**有确定性判据**。
- **改动文件**：`test/basic/test_disk_prefix_store_v4.cpp`（**只在现成测试文件内加用例 ⇒ 不改 CMakeLists**；该目标已定义 `FASTLLM_DISK_PREFIX_CACHE_TESTING=1`，`CMakeLists.txt:775`）。
- **不新增产品行为**：b2 的注入点（`FASTLLM_DISK_CACHE_FAIL_PRESERVE_FLUSH`）在 `#ifdef FASTLLM_DISK_PREFIX_CACHE_TESTING` 内，产品库不含该分支。
- **编译验证（铁律③）**：`make -j36 disk_prefix_store_test` → `rc=0`、`error:` 0，日志确认**重编了** `test_disk_prefix_store_v4.cpp.o`。
- **实测**：全新 `TMPDIR` 连跑 **3 次，全部 `rc=0`、`FAIL=0`**。

## 2. 五个用例与其实测结果

| 用例 | 主项 | 核心断言 | 实测 |
|---|---|---|---|
| `d5DanglingRefIsNeverPublished` | **主#2** | 毒检查点（悬空引用）**不得可见**：`LiveCheckpoints()==0` ＋ `Checkpoints().empty()` ＋ `durable_checkpoints_cum==0` | ✅ PASS |
| `d5WithheldIsNotCountedDurable` | **主#5** | 被扣下的检查点**不得伪装成已落盘**：`durable_checkpoints_cum==0` ＋ `Checkpoints()` 缺席 ＋ `LiveCheckpoints()==0` | ✅ PASS |
| `d5SelfCheckIsNonEmpty` | **主#13** | 门⑦**非空**（a5 空头通过的反面）：`!Checkpoints().empty()` ＋ `SelfCheckFunctional(details)==0` ＋ 逐条 `Load()` | ✅ PASS |
| `d5PreserveStagedOnPrepFailure` | **主#6** | 备菜失败→出队→**保字节分支执行**：`preserved_on_drop>=1` ＋ `unpreserved_drops==0` ＋ `HasObject(保下来的对象)` ＋ 未发布 | ✅ PASS |
| `d5PreserveFlushFailureIsNotSwallowed` | **主#7** | 同上 ＋ `FASTLLM_DISK_CACHE_FAIL_PRESERVE_FLUSH=1` ⇒ `preserve_flush_failures>=1`（**失败不被吞**） | ✅ PASS |

## 3. 实测日志原文（三条关键，证明路径真的走到了）

```
[Prefix SSD] v4 rescued-uncommitted-bytes: key=0914135… objects=1 bytes=351 (checkpoint NOT published).
[Prefix SSD] v4 preserve-before-drop (reap-pending): staged=1 objects=0 key=be61f578… preserved_on_drop=1.
[Prefix SSD] v4 preserved-not-published: key=be61f578… bytes=2048 staged=1 objects=0 (unprepared-staged).
[Prefix SSD] v4 PRESERVE-FLUSH-FAILED: v4_preserve_flush_failed_injected key=be61f578… preserve_flush_failures=1.
```

- 第 1 行 ⇒ 主#2/#5 的构造走的是**提交阶段失败 + 批1「抢救未提交字节」**路径（不是发布闸门）。
- 第 2/3 行 ⇒ 主#6 的保字节分支**确实执行**（`(unprepared-staged)` ＝ 备菜未完成即被丢弃的作业）。
- 第 4 行 ⇒ 主#7 的注入生效，且失败**被计数、被打印、未被吞**。

## 4. 主#6／#7 的触发链（R1b 已逐环核实；本用例实测证实）

`family` 非 digest ⇒ `PrepareStagedJob` 首个 `Check`（`disk_prefix_cache.cpp:3088`）抛 `invalid_checkpoint_metadata`
⇒ `RunPrep` 的 `if(!ok)` 把结果槽置 `finished`（`:3065-3073`）
⇒ 出队点视其为"已完成"（`PruneFinishedHead` 守卫 `:2792`）
⇒ `PreserveBeforeDropLocked` 的早返回（`:2713` 的 `staged.empty() && objects.empty()`）不成立
⇒ `SubmitPrepared` 交给 actor，`preserveOnly = !job->staged.empty()`（`:3253`）为真 ⇒ **保字节分支执行**。

> 说明：`SubmitStaged`（`:5320-5337`）**请求线程不做 family/state 校验**，故坏 family 能入队并在备菜期失败——这是本用例能确定性触发的前提。

## 5. 覆盖边界（**如实列出，不谎称已全覆盖**）

1. **发布闸门子路径**（悬空引用放在 `kv` bundle 里 ⇒ `v4_publish_withheld`／`publish_refused_checkpoints`）：
   本套件**未覆盖**；它由既有 T0 探针 `evidence/tools/cancel_publish_probe.cpp` 用例 [A] 覆盖
   （该探针**不在 6 个 CMake 测试目标内**，本会话曾实测其 `[A] accepted=1/published=0/missing=1 ⇒ PASS`）。
2. **主#5 的"扣下"语义**在本套件内是通过"提交失败即不可见/不可计"体现的，**未单独构造 `withheld` 分支**。
3. 断言**不依赖 stdout 捕获**（`SelfCheck()` 是 `void`，其四元组只在打印里；本套件改用公开 `Checkpoints()` ＋
   `SelfCheckFunctional()` 组合，故"checkpoints 非空"可判，但**打印行本身的四元组未断言**）。

## 6. 未验证项（不得当结论）

1. **主#4（S1 adopt 回退）** 的模型侧可达性 —— 仍未核。
2. **主#10／#11／#12** —— 本阶段**未采集**（属阶段 2 的 GPU 段）。
3. **门④ 两层判据（D6）** 仍未在真实跑里执行过（其自检 11/11 用的是构造数据）。
4. 本阶段新增用例**只跑在本机 CPU**；是否会改变真实跑的时序/行为：**不会**（仅测试文件改动，产品库未变——
   库 sha 仍为 `fe210552…`）。
