# 「唯一一次」实机验收硬合同（2026-10-02，用户纪律④⑤⑥⑦）

> 目的：杜绝 r10 那样的"注定拿不到决定性数据的跑"。开跑前必须逐条核对本文件；跑中不得在关键数字之前停；拿到停机触发点立刻停机。

## 1. 最小充分证据集（必须一次拿齐，缺一不算通过）
| # | 判据 | 具体数字/证据 | 取自哪里 |
|---|---|---|---|
| ① | **零丢点** | `write_skipped` 按 reason 统计全部为 0（`queue_limit`/`ssd_d2_submit`/`host_budget_*`/`gpu_pin_budget`）；另报 `degraded=0`、`expected_checkpoints==durable_checkpoints` | `server.log` + `ssd-watermark`/`v4-store-cum` 行 |
| ② | **可持续** | 每检查点 `enqueue→durable` 的 **p50/P95/max**，判据 μ ≤ λ/1.2 且 **max 不超线**；报告队列/保留字节高水位与是否持续正斜率 | `v4-durable`/`export-profile` 行 |
| ③ | **重启命中 ≥99%** | 重启后重放最长请求：`restore: cached=<N> all=<M>`，要求 `N/M ≥ 0.99`（上轮 143,360/256,026 = 56%） | `server-restart.log` |
| ④ | **输出逐字节一致** | H（`--prefix_cache_restore_policy always`，经预热写盘→重启→重放，**真 SSD 命中**）与 **M = `--prefix_cache false`（完全不开缓存）** 同输入 `temperature=0`，输出 sha256 **全等** | `ssd_output_ab.py` H/M/compare |
| | | **M 口径已定（2026-10-02，无需再拍板）**：取字面"不开缓存"。理由：它**严格强于** `restore never`（若与完全不开缓存逐字节一致，则"只不恢复"的情形自动成立），且起服次数相同、不额外耗电。 | 同上 |
| ⑤ | **恢复字节一致** | 按链恢复的 KV 与写入时逐字节相同（CPU 探针 + 本轮冻结版本复验） | `routeb_probe`/单测 |
| ⑥ | **独立审计通过** | `测试/ssd_audit_cache_v4.py` exit=0，且 `missing_refs=0`、`orphan_leaked=0`、`catalog_journal_consistent=true`、`block_chain.catalog_block_edges_checked>0` | `audit.log` |
| ⑦ | **自检** | `FASTLLM_PREFIX_CACHE_SELFCHECK` 行 `unrestorable=0`（已发布==可恢复）。**取数口径修正（2026-10-03，RCA 4）**：SELFCHECK 只在**进程内 store 首次创建**时打印一次 ⇒ 首启那行必然是 `checkpoints=0` 的空检查，**真实覆盖来自重启阶段的 `server-restart.log`**，必须取"`server.log` + `server-restart.log` 的**最后一条**"。空检查（checkpoints=0）或 `SELFCHECK-COVERAGE` 显示 `PARTIAL`（被上限截断）**一律不得判 PASS** | `server.log` + `server-restart.log`（取末条） |
| ⑧ | **资源清零** | 无 ftllm 进程、端口 8081 空、GPU5–9 显存归零 | `ss -ltnp`/`ps`/`nvidia-smi` |

## 2. 必须跑到哪个阶段（阶段清单，缺一即作废）
1. lane A 16 条 → 2. lane C 3 条并发 → 3. **lane B 累积到 ≥256,000（必须进入长上下文丢点区）** → 4. 停服（native drain）→ 5. 独立审计 → 6. 重启服务 → 7. 重放最长两条测命中 → 8. **输出一致性 H 阶段 → M 阶段 → compare**。
> 阶段 3 未进入、或阶段 6/8 未执行 ⇒ **该轮作废**，不得计为验收。

## 3. 停机触发点
- **唯一触发点**：阶段 8 的 `compare` 打印出每条请求的 sha256 对比结果之后。
- 立刻执行：SIGTERM 全部**自有** PID（验收脚本 + 服务端），等待退出（最长 180 s，仅重复 SIGTERM），确认 GPU5–9 显存归零。
- **禁止**：在阶段 8 之前因"看起来久"停机；拿到结果后再跑任何"顺手验证"。

- **2026-10-02 修订（r12 实测教训，本节仅追加、原文保留作历史）**：上面的"唯一触发点"口径已被下面三条"**取其一**"口径取代（同一天用户死命令："一旦拿到数据，或者已注定失败就退出""零进展也要退出"）。三条触发哪个先到就在**那一刻**停机：
  1. **拿到关键数据**：驱动日志 `one-session.log` 出现 `compare rc=`；
  2. **已注定失败**：`server.log` 出现任何 `write_skipped`（判据①零丢点已不可能达标）；
  3. **零进展挂起（stall）** —— 本节追加的新触发，判据（看门狗 `evidence/tools/stop_on_trigger.sh`，需**同时**成立）：
     - **模型已就绪**：本轮驱动进度日志（`<tag>-main.log`）出现 `服务就绪`；兜底：无 `<tag>-main.log` 时要求 `server.log` 出现 `Warmup`（比"server.log 已存在"更严，避开权重加载期）；
     - **进程仍存活**：日志里最后一次 `服务就绪 pid=N` 的进程 N 仍存在，且 driver 仍存活；
     - **零进展**：run-dir 下最新 `server.log` 的字节数**连续 N 秒毫无增长**；
     - **GPU 确实空闲**：`nvidia-smi -i 5,6,7,8,9 --query-gpu=utilization.gpu` **利用率全部为 0**（看门狗内部连采 3 次、间隔 1 s，避免瞬时抖动误判）；利用率不可读时退而要求显存与窗口起点逐项相同。GPU 无法确认空闲 ⇒ **不触发**（宁可不触发也不误停；CPU% 只作为报告证据、不作为触发门槛）。
  - **N 值**：默认 **N=180 秒**；可用看门狗第 6 个参数 `<stall_secs>` 或环境变量 `WATCHDOG_STALL_SECS` 覆盖（第 6 参数优先；`0` = 关闭第三触发）。取 180 的理由：r9 实测最慢单请求 156 s（正常生成时 GPU 忙）< 180 s；而 r12 的挂起是"server.log 30 s 零增长 + 服务端 376% CPU 空转 + GPU 利用率 0 + `write_skipped=0`"持续存在，180 s 足以确认且不会把长生成误判为挂起。
  - **触发后动作**：与①②相同 —— 按**进程树**只对自有 PID 发 SIGTERM（不用 SIGKILL、不用 pkill）、核对 `pgrep -x ftllm` 与 GPU5–9 显存、写 STOP-REPORT。报告"触发原因"写明 **`零进展挂起（stall）`**，并附：**最后一次增长时间、当前字节数、服务进程与 driver 进程树的本窗口平均 CPU%、GPU5–9 利用率采样、显存采样**，以及"已排除加载/审计"的说明。
  - **加载/审计期不误判（四道闸，看门狗注释与 STOP-REPORT 同步写明）**：
    1. **加载期**：尚无 `服务就绪`/`Warmup` ⇒ 直接跳过（权重加载、预热阶段 GPU 与日志都可能短暂静止，"零增长 + GPU 空闲"不等于挂起）；
    2. **停服/审计期**：驱动日志里**最后一个阶段标记**是 `停服`/`审计` ⇒ 跳过（native drain 与独立审计阶段 GPU 本就空闲、`server.log` 本就不增长，属正常）；
    3. **重启空窗/收尾**：最后一次 `服务就绪 pid=N` 的进程已不存在 ⇒ 跳过（主验收脚本收尾会 `stop_server`，之后的输出一致性 AB 阶段主 `server.log` 必然静止）；
    4. **正常长生成**：只要 `server.log` 仍在增长，或 GPU 利用率非 0，就不触发 —— 用"**GPU 是否真在干活**"而非"请求花了多久"来区分"长生成"与"真挂起"。

## 4. 预计时长与耗电
| 阶段 | 预计 | 说明 |
|---|---|---|
| 模型加载 | 3–5 min | 5 卡 |
| lane A / C / B | 4 + 2 + 12 min | 依据 r9 实测 |
| drain + 审计 | 3–6 min | 审计读 40 GB 级日志 |
| 重启 + 重放 | 5–7 min | 含 256K prefill |
| 输出一致性 H + M | 10–16 min | 两次起服 + 同一批请求 |
| **合计** | **约 40–55 min** | 5 卡全程；**一次性跑完** |

## 5. 开跑前置检查（逐条打勾才允许启动）
- [ ] GPU5–9 **空闲**（`nvidia-smi` 显存 < 2000 MiB；若被**非我方**任务占用 ⇒ 只报告并等待，严禁 kill）
- [ ] 候选冻结：库 sha256 + 源码 HEAD + `git diff --stat` 已记录进 baseline manifest
- [ ] `run-dir` **不存在**（绝对路径）、磁盘余量 ≥ 60 GB
- [ ] **绝对路径**：`--run-dir`/`--library`/`--repo` 全部绝对路径（相对路径导致过审计误报）
- [ ] **唯一日志名**（含日期/标签，不复用旧文件）
- [ ] 口径：`--interval 256`、`--final-tokens 256000`、`storage_version=4`、`SSD_HOST_LIMIT_MB=2048`、**GPU pin 用默认**（不设 `FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB`）、`FASTLLM_PREFIX_CACHE_SELFCHECK=1`
- [ ] 输出一致性脚本已适配完成且 `--help` 正常
- [ ] 编译已完成且 CPU 全绿（本次跑的库就是候选冻结指纹）
- [ ] **冻结 manifest 已生成**（`evidence/tools/make_baseline_manifest.py --library <abs .so> --repo <abs worktree> --out <见下> --cpu-green`），并在开跑前用 `--check` 复核现场一致：
  - 自测已知行为：一致 → `BASELINE OK`（rc=0）；任一指纹不符 → `BASELINE MISMATCH`（rc=1，拒绝开跑）
  - ⚠️ **顺序与位置纪律（两次自伤换来的）**：
    1. manifest 必须在**开跑前最后一次提交之后**生成；生成后到开跑之间不得再有任何提交/改动；
    2. **跑时 manifest 写到被 gitignore 的 `build-rewrite/BASELINE-FROZEN.json`**，这样工作区 `git diff --stat` 为空
       （runner 自己算 diff 时**不会**排除 manifest 文件；若把它放在已跟踪的 evidence/ 下并修改，runner 会判不一致拒跑）；
    3. 跑完后把该文件**复制**进 `evidence/machine-accept-20261001/` 作为历史记录随本轮证据提交。

## 6. 失败处置（不得自行重跑）
任一步失败 ⇒ 保留全部证据（日志/JSON/审计/`state.json`）⇒ 立刻停机 ⇒ 如实报告"哪条判据、什么现象、初步定位" ⇒ **等用户指令**。补救性重跑须受"不许跑无效数据"约束并重新核对本文件。

---

## 7. 2026-10-04 修订（交接轮）：门③算术、容量口径、门②"线"、基线前置

> 本节仅追加，上文原文保留作历史。

1. **门③（重启命中 ≥99%）算术已算清**：实测规律 **`cached = floor(all / interval) × interval`**（缺口恒为"最后一个不满 interval 的尾巴"）。
   - 实测指纹（`fix-bg-a1`，`interval=2048`）：`cached=38912 = 19×2048`、`8192 = 4×2048`，日志 `candidates=19` / `4` 一一对应；`40179//2048*2048=38912`。
   - 本文件 §5 口径 `--interval 256` ⇒ `256026 → 256000`，即 **256000/256026 = 99.99% ≥ 99%，算术达标**。
   - ⚠️ **驱动尚不检查此门**：`测试/ssd_random_seg_acceptance.py` 门⑤判据只写 `hit_ok = cached > 0`（约 :578），96.85% 也会 `all_pass=true`。**开跑前必须改为 ≥99%**，否则门③为空盖章。
   - **压缩配置（interval 变大）会改变该判据的含义 ⇒ T1 短跑数据不得用于判门③。**
2. **容量口径更正**：`v4-store-cum` 的 `live_bytes` 每检查点增量为 **188,840,239 B / 2048 token = 92,207 B/token**（interval=2048 实测恒定）。
   旧文档里"1000 检查点 × 189 MB ≈ 189 GB"属**重复计数**——189 MB 是 **2048 token** 的增量，不是每检查点的固定开销；interval=256 时每检查点增量约 **23.6 MB**。开跑前用 catalog 实测复核，勿沿用 189 GB。
3. **门②的"max 不超线"仍未定义**：`fix-bg-a1` 实测 median 1120.9 ms、p95 4835.3 ms、max 6147.1 ms、λ 2884.8 ms ⇒ μ/λ = 0.389 通过，但 p95/λ = 1.68、max/λ = 2.13。**"线"必须在开跑前定死**，否则该门无法判定。另注：λ 由本轮落盘检查点数算出，丢点越多 λ 越大、越容易通过，属**循环判据**，报告中必须写明。
4. **基线前置**：`build-rewrite/BASELINE-FROZEN.json` 已过期（冻在 git `7c626536` / 库 sha `8f8a9c4a…` / 116,551,744 B；现为 `e8ec8316` / `7125db99…` / 116,567,232 B）⇒ **开跑前必须重冻**，否则 `--check` 报 `BASELINE MISMATCH` 拒绝开跑。
5. **门⑦成本**：自检实测约 **3.46 s/检查点**（`mark-a1`：58 检查点 = 200.7 s），interval=256 下约 1000 检查点 ⇒ 外推 **≈58 min**，且与验收跑并发抢 CPU/磁盘；取数口径仍按 §1 ⑦（取 `server.log` + `server-restart.log` 的**最后一条**，空检查/`PARTIAL` 不得判 PASS）。

---

## 8. 2026-10-03 修订（批0，用户批准"批0+批0-b+批1（T0优先）"）

> 本节仅追加，上文原文保留作历史。以下三条把原本"未定义 / 结构性取不到"的判据**定死**。

1. **门②的"线" = p99 ≤ 10 s**（替代 §1 ② 中未定义的"max 不超线"）。
   - 判据：每检查点 `enqueue→durable` 的 **p99 ≤ 10000 ms**，且仍须满足 **μ ≤ λ/1.2**。
   - 报告必须同时给出 **p50 / p95 / p99 / max / λ / 队列与保留字节高水位**。
   - ⚠️ **λ 是循环判据**（由本轮落盘检查点数算出，丢点越多 λ 越大、越容易通过）⇒ 只作参考量，**不得单独作为达标依据**。
   - 取数：`v4-durable` 行的 `accept_to_durable_ms`（driver 已同时输出 median/p95/**p99**/max）。
2. **门⑦口径 = A+B（写时校验 + 开机轻量一致性检查 + 离线深审）**。
   - **写时校验**：沿用现有"发布前 fail-closed + 逐对象摘要"（`src/utils/disk_prefix_cache.cpp` 的发布闸门与对象摘要）。
   - **开机轻量**：`FASTLLM_PREFIX_CACHE_SELFCHECK=1` 的自检允许**有限覆盖**（`FASTLLM_PREFIX_CACHE_SELFCHECK_MAX`，默认 0=全量）；`SELFCHECK-COVERAGE` 行必须打印 `checked/total` 与 `FULL/PARTIAL`，**报告中必须如实写明覆盖比例**。
   - **离线深审**：由 `测试/ssd_audit_cache_v4.py`（即门⑥）承担完整深审，须给出 `missing_refs=0` / `orphan_leaked=0` / `catalog_journal_consistent=true` / `catalog_block_edges_checked>0`。
   - **判 PASS 条件**：轻量自检**末条**（取 `server.log` + `server-restart.log` 的**最后一条**）`unrestorable==0` **且** 离线深审四字段全过。`checkpoints=0` 的空检查仍**不得**判 PASS；**轻量覆盖不等于完整深审**。
   - 理由（用户 2026-10-04 当面判定成立的"本末倒置"）：**不得把全量深挖放在服务启动 / 首个请求路径上**——那会直接抵消前缀缓存的收益（T1 实测 206 s；256k 规模外推小时级）。
3. **门⑤（按链恢复逐字节一致）取数步骤**——现状是"结构性未取得"：`evidence/tools/run_one_session.sh` **不跑** `routeb_probe`，而 `evidence/tools/extract_verdict.py:86-88` 只认 `<run-dir>/*/routeb-probe.log`（回退 `logdir/run-*-routeb-probe.log`）。
   - 因此 **T2 之后必须补跑**（CPU 即可，不需要 GPU）：
     ```bash
     cd <repo>/build-rewrite && ./routeb_probe > <run-dir>/<tag>/routeb-probe.log 2>&1
     ```
     （探针的**确切参数**以 `./routeb_probe --help` 为准；`EXPERIENCE.md` #362 记录的是无参用法。若探针需要指定缓存目录，必须指向**本轮 run-dir 的 cache**。）
   - **复验对象必须是本轮冻结的库与 store**：本轮若改过任何源码，须**先重建探针**再跑（探针直接编译产品源码，重建即自动对齐本轮源码）。
   - 该步骤**不在 T2 窗口内**（不增加误停/超时风险），但**必须写进本轮证据集**；未跑则门⑤按"未取得"如实上报，不得视为通过。
   - **建议在 `run_one_session.sh` 末尾追加该补跑步骤**，避免依赖人工记忆（该脚本目前以 `exit $CMP_RC` 结束，见 `:69`）。
