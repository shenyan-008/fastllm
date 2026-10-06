# 并行只读核查结论（跑中，未提交）

- 日期：2026-10-04，核查时间：`t1-i256-a4` 跑进行中（阶段 0）
- 性质：**全部为只读核查**（读源码/日志/工具），未改任何脚本、未提交、未占用 CPU/GPU
- 依据规则：R3（禁止只凭关键词下"未触发/无证据"结论）、R5（区分已验证事实与推断）

---

## §1 门③ 新口径与"两份判据来源"对齐

### 1.1 新口径定义（已落地，driver）

通过条件（`测试/ssd_random_seg_acceptance.py` 门③ 块）：

```
cached > 0  且  cached % G == 0  且  prompt_tokens - cached < G
G = --checkpoint-granularity（默认 2048；＝ model->GetChunkedPrefillSize()）
```

同时输出观测量：`gap`、`ratio`、`ratio_ok(≥0.99)`、`candidates`（来自 `server-restart.log` 的 `lookup: … candidates=N`）。

### 1.2 问题：另一份判据来源还没对齐（已验证事实）

`evidence/tools/extract_verdict.py:154-159` **自己独立判门③**，与 driver 无关：

```python
restore = re.findall(r"restore: cached=(\d+) need_recompute=(\d+) all=(\d+)", read(restart_log))
cached, need, allt = map(int, restore[-1])
ratio = cached / allt if allt else 0.0
rows.append(("③ 重启命中 ≥99%", "PASS" if ratio >= 0.99 else "FAIL", ...))
```

⇒ **driver 判 PASS（对齐零缺口），`extract_verdict.py` 仍会报 FAIL（ratio < 0.99）**，两份判据自相矛盾。
这正是 `EXPERIENCE.md:435`（"合同判据必须逐条落到驱动里，交付前必须把合同与驱动判据表逐条对齐"）的同类问题，只是这次出在**第三个判据来源**上。

**影响面（已验证）**：`extract_verdict.py` 是出"八门成绩单"的工具，用法见 `AGENT_HANDOFF.md:458`
（`python3 evidence/tools/extract_verdict.py --logdir <log-dir> --rundir <run-dir> --tag <tag>`）。

**修正方案（跑完统一做，跑中不动它）**：
1. 门③ 优先读 driver 的 `summary.json → verdict['合同③重启命中≥99%']`（含 `criterion/granularity/detail`）；
2. 读不到时退化为"对齐零缺口"自算（从 `server-restart.log` 取 `cached/all`，G 由 `--granularity` 或 env 传入）；
3. `ratio` 只作为**附注**打印，不再单独决定 PASS/FAIL；
4. 与 driver 的一致性由一次**离线回放**验证（用 `t1-i256-a3` 的 `38912/40179` 与 `8192/9034`：G=2048 ⇒ 两份都 PASS；若人为取 G=256 ⇒ 两份都 FAIL）。

---

## §2 阶段 2 起服口径漂移（我上一批留下的缺陷，如实更正）

### 2.1 已验证事实

- `测试/ssd_output_ab.py:392-415` 有**自己的** `server_cmd()`（docstring 自称"参数照 `ssd_write_acceptance.py::server_cmd()`"），**没有 `--chunked_prefill_size`**，也不读 `SSD_CHUNKED_PREFILL`。
- ⇒ 若阶段 0 探针判定"粒度变细"、阶段 1 用 `chunked_prefill=256`，**阶段 2 的 H/H2/M 仍是默认 2048**。
- ⇒ 我在 `run_one_session.sh` 注释与 `SESSION-LEDGER-20261004.md` §11.3 写的"最终会传给**所有**起服点"**不成立**，属**我写错**，须更正（跑完连同代码一起改）。

### 2.2 对本轮（t1-i256-a4）门④ 的影响：**无**（门④ 仍有效）

门④ 的判据是 **H × M 在阶段 2 内部互比**（H＝`prefix_cache true`+`restore always`；M＝`prefix_cache false`），
两侧同为默认 2048 ⇒ **内部口径一致，比较有效**。漂移只发生在"阶段 1 ↔ 阶段 2"之间，而没有任何门跨这两个阶段比较。

### 2.3 起服点全量枚举（只读）

| 起服点 | 是否参与本轮流水线 |
|---|---|
| `测试/ssd_random_seg_acceptance.py`（driver，传 `--interval`） | 是（阶段 1） |
| `测试/ssd_write_acceptance.py::server_cmd`（driver 实际调用） | 是（阶段 1） |
| `测试/ssd_output_ab.py::server_cmd`（自带） | 是（阶段 2 H/H2/M） |
| `fastllm-ssd-rewrite/evidence/tools/*.py`（上述两份的入库副本） | 否（留证快照，权威源在 `测试/`） |
| `fastllm-ssd-rewrite/.scratch-prebatch0-20261003/`、`测试/.scratch-s4-backup-20261003/`、`测试/.scratch-d1-verify/`、`evidence/machine-accept-20261001/BACKUP-*.py` | 否（历史备份） |
| `fastllm*/tools/fastllm_pytools/{util,persistent_prefix}.py`（含别的 worktree `fastllm-ab-ref`/`fastllm-tp5-pp2`） | 否（产品 CLI 定义，非本验收脚本） |

**修正方案（跑完做）**：给 `测试/ssd_output_ab.py::server_cmd` 加同款通道（`SSD_CHUNKED_PREFILL>0` ⇒ 追加
`--chunked_prefill_size`），并同步入库副本与 `SNAPSHOT-MANIFEST.txt`。

---

## §3 主#4（S1 adopt fallback）可达性核查

### 3.1 代码触发链（已验证，`src/models/qwen3_5_persistent.inc`）

| 环节 | 位置 | 条件 |
|---|---|---|
| 进入 adopt 段 | `:1427` | `state->issued == 0 && ctx->cacheLen > 0`（本请求已有可持久前缀、且本 context 尚未导出任何字节） |
| 同长度采用（含 3 次有界重试） | `:1466-1479` | 按键 Load 失败时按"家族+长度+前缀"回退查真键 |
| **回退到更旧父记录（S1 本体）** | `:1486-1500` | **精确长度父记录 3 次尝试均失败**（`!adopted`）⇒ 按长度降序取 `entry.length < ctx->cacheLen` 且键自校验通过者，采用其 kv、把 `issued` 推到该长度 |
| 成功留痕 | `:1497` | `[Prefix SSD] parent-adopt fallback: cacheLen=%d adopted_older=%d key=%s` |
| 失败留痕 | `:1505-1507` | `[Prefix SSD] parent-adopt failed: cacheLen=%d prefix=%s reason=%s` |

### 3.2 为什么"日志 0 次"**不能**判"未触发"（R3）

- **成功路径（首试同长度采用）完全不打日志** ⇒ 0 次 `fallback` / 0 次 `failed` 有两种解释，**无法区分**：
  ①adopt 段根本没被进入；②进入了且每次都首试成功。
- **无状态量**：`:1443-1467` 只置局部 `bool adopted`，没有 `++`/atomic/Profile 计数可查（已在 `.inc` 内 grep 核对）。
- 实机计数（只读）：`t1-i256-a3` 与 `t1-post-d6-a5` 两份日志中 `parent-adopt fallback` = 0、`parent-adopt failed` = 0
  （`t1-i256-a2` 被预检拒跑、无 server.log，无可计数）。

### 3.3 新发现的便宜可观测通道（可直接复用）

`traceStage`（`:1384-1390`）在 adopt 段打了三个阶段点：`adopt_begin` / `adopt_done` / `adopt_failed`；
门控在 `:120-126` —— **默认关闭，`FASTLLM_PREFIX_CACHE_CAPTURE_TRACE=1` 打开**。

⇒ 下一次 T1 只要带上该 env，即可**确定性区分**："没进这条路"（无 `adopt_begin`）／"进了且成功"（有 `begin` 有 `done`、无 `fallback`）／"进了且走了回退"（有 `fallback` 行）。
**注意**（如实）：这只回答"进入/成功/失败"，**不**回答"回退分支是否被覆盖到"——若同长度父记录总是可用，回退分支就仍不会被走到；要覆盖它需构造"精确长度父记录不可用"的场景（属测试设计，另行安排）。

---

## §4 待改清单（**跑完统一做；跑中一律不动**，避免改变正在进行的跑的产物）

| # | 文件 | 改动 | 依据 |
|---|---|---|---|
| 1 | `测试/ssd_output_ab.py` + `evidence/tools/ssd_output_ab.py` | `server_cmd` 加 `SSD_CHUNKED_PREFILL` 通道 | §2 |
| 2 | `evidence/tools/extract_verdict.py` | 门③ 改"优先读 driver verdict，退化时按对齐零缺口自算，ratio 仅附注" | §1 |
| 3 | `evidence/tools/run_one_session.sh` | 更正"会传给所有起服点"的**错误注释** | §2.1 |
| 4 | `evidence/machine-accept-20261001/SESSION-LEDGER-20261004.md` §11.3 | 同 3 的更正 | §2.1 |
| 5 | `evidence/tools/SNAPSHOT-MANIFEST.txt` | 1、2 改后各追加 DRIVER+SNAPSHOT 行 | 快照纪律 |

## §5 未验证 / 不确定（不得当结论）

- `extract_verdict.py` 是否还有**其它**与 driver 不一致的判据项（本次只核了门③）——**未逐项核**。
- 阶段 2 的 H/H2/M 若改用 `chunked_prefill=256`（改动 #1 之后）是否仍能稳定产出（检查点 ×8 ⇒ 写压风险）——**未实测**。
- `FASTLLM_PREFIX_CACHE_CAPTURE_TRACE=1` 对跑的**性能/产物**影响——**未实测**（推断：仅多 stderr 打印，量级为每检查点常数行）。

---

## §6 追加（2026-10-04，出自 t1-i256-a4 的 `extract_verdict` 实跑对照）

对同一跑分别用 driver（`summary.json`）与 `extract_verdict.py` 出判据，**除已修的门③ 外，还有两处不一致**：

| 门 | driver | `extract_verdict.py` | 差异性质 |
|---|---|---|---|
| ② 可持续 | **true**：`mu_median=1187.315 ms`、`λ=2888.523 ms`、`μ≤λ/1.2 ⇒ 1187≤2407` | **FAIL**：`μ p50=2577.6 ms`、`λ=0.764 s/点`、`限=636.5 ms` | **连取数口径都不同**：driver 取全量 `v4-durable` 行；extract_verdict 取 **lane B 窗口内**的 `v4-durable`。⇒ μ 与 λ 都不是同一个量 |
| ⑦ SELFCHECK | **true**：`present && unrestorable==0 && manifest_missing==0` | **未取得**：末条 `checkpoints=0 checked=0 restorable=0`（**空检查**）⇒ 判"不构成有效覆盖" | 两者对"空检查算不算通过"口径不同。按 `EXPERIENCE.md:421`（"必须同时校验内容非空/覆盖数>0"）与 `EXPERIENCE.md:408`（T2 首次启动必然空检查，真实那行在 `server-restart.log`）⇒ **extract_verdict 的严格读法更对，driver 的门⑦ 有空盖章风险**；但须先确认它取的是哪一份日志的末条 |

**⇒ 待拍板/待修（未改，等指令）**：①门② 统一取数窗口与 μ/λ 定义；②门⑦ 明确"空检查不得判 PASS"并固定"取 server.log + server-restart.log 的末条"。
**教训**：同一份日志存在**多个判据消费方**（driver / extract_verdict / 包装器横幅）时，必须逐个对齐；本次只对齐了门③。
