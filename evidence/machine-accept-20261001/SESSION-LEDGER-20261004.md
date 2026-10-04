# 会话台账（2026-10-04）：实机跑次 · 失败原因 · CPU 现状 · 指纹 · 结论索引

> 落盘动因：用户要求「**包括之前的全部有效数据、100% 确定的结论、采集到的准确数据，都必须全部落盘，禁止漏掉**」。
> 本文件只记录**已验证事实**（日志原文、`state.json` 字段、实测输出、`文件:行号`）；推断一律标注；未验证项在 §5 逐条列出。

---

## 1. 实机跑次台账（T1 系列，全部 tag 前缀 `t1-post-d6-`）

统一配方（除注明外）：`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=29`、`SSD_HOST_LIMIT_MB=600`、
`ONE_SESSION_INTERVAL=2048`、`ONE_SESSION_FINAL_TOKENS=40000`、`traffic=6`、`concurrency=3`、`disk-gb=16`（压缩额度口径，**不得判门③**）。

| # | tag | 结果 | 失败／终止原因（原文或字段） | 证据位置 |
|---|---|---|---|---|
| 1 | `a1` | 主验收 **rc=1** | **我自己 批0 的驱动 bug**：`state.json` → `stage=lanes`，`exit_code=1`，`failure_reason="AttributeError: 'list' object has no attribute 'get'"`（`测试/ssd_random_seg_acceptance.py:788` 往 verdict 塞了列表键、`:794` 打印行未过滤非字典值） | `evidence/machine-accept-20261001/t1-post-d6-a1/` |
| 2 | `a2` | **被外部掐断** | `state.json` 停在 `state=running / stage=lanes`，无终态写入；进程全无、GPU 归零 ⇒ 会话/goal 重启清掉了后台 job（`nohup` 单用兜不住） | `t1-post-d6-a2/` |
| 3 | `a3` | 主验收阶段**完成**；**重启阶段被掐断** | 主验收：三 lane 完成、`停服 exit=-15`、`审计 returncode=0`、`[v4-audit] 1/1 通过`、全 lane `skip=0`、B 段命中 6144→30720；随后 `server-restart.log` 停在模型加载，`state.json` 停在 running、无终态 | `t1-post-d6-a3/` |
| 4 | `a4` | **开跑 0.3 秒被拒** | `failure_reason="RuntimeError: baseline 绑定失败，拒绝开跑（改动产品后旧矩阵不得继承为新版本通过，§16.2）: git HEAD: baseline=9ce96afb… actual=d3c16caf…"`（我提交后未重冻） | `t1-post-d6-a4/` |
| 5 | `a5` | 主验收**完整收口**（含重启阶段） | `all_pass=False`；唯一 false＝`合同③重启命中≥99%`（B-final 0.968466＝38912/40179；A-1 0.906797＝8192/9034）——**已证为 interval 粒度算术**（实测 `cached` 与 `floor(all/interval)*interval` 逐位相等）；AB 阶段只起头即按 `LIMITS.md`「拿到关键数字即 SIGTERM 停机」停掉 | `t1-post-d6-a5/`，含 `STAGE-REPORT.md` |

**a5 判据原文（`main.log:27`）**：`合同①零丢点=true`、`合同①附:expected==durable=true`、`合同②可持续=true`、
`合同③重启命中≥99%=false`、`合同④/⑤=null`、`合同⑥独立审计=true`、`合同⑦自检SELFCHECK=true`、`合同⑧资源清零=true`、
`附:实时命中监控=true`、`附加:发布后引用不可读=0=true`、`附:drain 未超时=true`、`附:lane B 达标=true`、`附:配额淘汰=0=true`。
`main.log:23-25`：`服务就绪 pid=9222` → `重启重放 B-final: prompt=40179 cached=38912` → `重启重放 A-1: prompt=9034 cached=8192`。
`main.log:26`：严格档 `write_skipped/capture_skipped/degraded 全 0`。

---

## 2. CPU（T0）套件现状

**基线**：库 sha256 `fe2105529d9c57cf476d89bab6b644f6e95a9c35aeb9029ea256927ffda39d94`
（重编于 2026-10-04，源码含 a/b2 改动）；6 个目标**强制重编**（`make -j36`，日志确认重编 20 个对象、`error:` 0）。

| 目标 | rc | 说明 |
|---|---|---|
| `disk_prefix_store_test` | **0** | 通过（含 a5 之后的强制重编，曾验证 10/10 全绿） |
| `disk_prefix_cache_test` | **134（SIGABRT）** | **文档记载的基线既有失败**：`packedReadReuse` 断言 `first.rchar-before.rchar>=physical && second.rchar-first.rchar<physical/2` 失败（base `a9020bef` 起即失败，见 `EXPERIENCE.md:124/179`、`AGENT_HANDOFF.md:78`）⇒ `ctest -R disk_prefix` 一贯 **5/6** |
| `disk_prefix_coordinator_contract_test` | **0** | 通过 |
| `disk_prefix_format_test` | **0** | 通过 |
| `disk_prefix_hostlimit_test` | **0** | 通过 |
| `disk_prefix_storage_test` | **0** | 通过 |

⇒ **套件 5/6**；因此 **`--cpu-green` 不得声明**（manifest 记 `prerequisites_all_pass=false`）。

---

## 3. 指纹台账

**提交链（本会话）**：

| 提交 | 内容 |
|---|---|
| `1893c683` | 验收口径与 T1 通道（evidence）：合同§8＋包装器 D5＋探针 [C]＋快照清单＋3 快照 |
| `9ce96afb` | v4 写路径 主#9 保字节加固 ＋ P1-a 记录缓存失效机制 |
| `d3c16caf` | 验收驱动崩溃修复的留证快照与清单（`snapshot-572b7f82`） |
| `b06c91b6` | 阶段性提交：T1 #5（a5）阶段报告 |
| `8cc4a215` | 落盘：方案A 核对与执行记录（六份只读核对的一手证据） |
| `81498374` | 方案A 执行：门③ 口径分层（a）＋ 保字节写盘失败注入（b2） |

**库指纹变化**：`8547964e…`（含 P1-a；本次重冻前）→ **`fe210552…`**（b2 的代码重构所致；语义等价，产品路径行为不变）。

**基线**：`build-rewrite/BASELINE-FROZEN.json` → `git_head=81498374cc0874cf4204f2bf6abc28dcae4b76ba`、`library_sha256=fe210552…`、`git_diff_stat` 空 ⇒ **`BASELINE OK`**；`prerequisites_all_pass=false`。

**关键环境事实**：`CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75`（只编 SM75，已确认）；构建一律 `make -j36`（但"是否吃满 CPU"**从未在编译期采样 `ps` 验证**，见 §5）。

---

## 4. 100% 确定的结论索引（证据见 `PLAN-A-VERIFICATION-20261004.md`）

1. **门③ 只在 `interval=256` 下判定**；驱动内**没有** token 规模硬校验，"仅 interval=256"只是注释（`:18`/`:733`）。
2. **`cached = floor(all/interval)*interval` 不是代码公式**，只是实测规律（驱动直接采信接口 `cached_tokens`）。
3. **压缩额度（pin/host）不会让重启命中虚低**；只有 `--disk-gb` 过小导致的淘汰会。
4. **主#8（S4 逐窗＋keepalive）有实锤**：`export_protected_bytes` 58 条 × 64 MiB 非零，累加点唯一在 keepalive 循环内。
5. **主#9（取消保字节）有实锤**：`v4 cancel: released quota only (job keeps running, checkpoint will still be published) … cancelled_total=1`，随后 `enqueue: tokens=30720 checkpoint=yes`，且 `expected==durable` 成立。
6. **主#13（门⑦）在 a5 是"空头通过"**：`SELFCHECK: checkpoints=0 checked=0 restorable=0 unrestorable=0` ⇒ 按"且非空"口径**不成立**。
7. **主#2/#5/#13 可用现有 API 写出断言，无需新基础设施**；**主#14 的 expected 侧在 store 级不可能**（只在模型侧原子量＋printf）。
8. **主#6/#7 的保字节分支（`preserveOnly`）在当前代码下不可达**：三个出队点（`prune-finished-head`/`reap-pending`/`enqueue-backpressure`）丢的都是**已完成**作业，`PreserveBeforeDropLocked` 在 `:2752` 早返回。
9. **`packedReadReuse` 是基线既有失败**（5/6 的来源）。
10. **"编译产物陈旧"这个坑真实存在**：源码 mtime 被"保留式覆盖"时 `make` 不重编 ⇒ 必须核对"日志确实重编了目标文件"（本会话据此抓出过一次 `strictVerifyOffStillSafe` 的假红；11. **a3 死在重启阶段属外部掐断而非产品失败**（`state.json` 无终态写入）。

---

## 5. 未验证项（**不得当结论**）

1. **主#6/#7 的"备菜阶段失败后仍把作业交给 actor"路径是否可达**（另两个 `SubmitPrepared` 调用点 `:3033`/`:3085`）——未核。
2. **主#4（S1 adopt 回退）模型侧路径可达性**——未核。
3. **`-j36` 是否真吃满 CPU**——**从未在编译期采样 `ps`**（且本会话多为增量构建）。
4. **历史**从未跑过 `interval=256 且 final_tokens<256000` 的组合**（主#10 的小规模门③ 属首次）。
5. **门④ 两层判据（D6）从未在真实跑里执行过**（其自检 11/11 用的是构造数据）。
6. **MLPerf TEST07 原文、Trap-60 原文、vLLM `batch_invariance.md` 正文**——均未读到（网络不可达）。
7. `v4-durable` 关键词在 a5 `main.log` 中"未读到"这一点**未复核**（子代理报告与我在 a3 的观察不一致）。
