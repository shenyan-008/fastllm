# AGENT_HANDOFF 2026-10-04：SSD 持久前缀缓存（v4）接手总纲

> **本文件是唯一最新的交接**，取代 `AGENT_HANDOFF.md` 中 2026-10-03 及之前的全部"现场状态""下一步"描述。
> 旧文件保留作历史证据，**不得据此行动**。若两者冲突，以本文件为准。
> 本文件所有数字均为**实测或代码可查**，凡推断处已显式标注【推断】。

---

## 0. 一句话现状

功能**已经能跑通**：写盘 → 重启 → 读回 → 跳过重算。40k 上下文实测命中 38912 token、重放 20.6 s（冷启动需重算数百秒）。
但**八条硬验收门一条都没拿到（0/8）**，卡点集中在**长上下文（≥147456、目标 256000）下的丢点、悬空引用、重启命中率**。

---

## 1. 现场状态（交接时点实测）

| 项 | 值 |
|---|---|
| 分支 | `feat/ssd-write-core-v4`（禁止 merge / push master） |
| HEAD | `e8ec8316` |
| 工作区 | **无已跟踪改动**；119 个未跟踪项（历史证据目录等，全部保留不删） |
| 仓库根空文件 | `64`（0 字节，未跟踪，来源不明，属卫生问题，勿删、留待移入 `.trash/`） |
| 库路径 | `/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so` |
| 库 sha256 | `7125db99b4d665052f6da46f5416f7badbf7496171d1c946ff984c3f56c6792c` |
| 库大小/时间 | 116,567,232 B / 2026-10-03 20:39 |
| 进程 | **无 ftllm 进程** |
| GPU | **0–9 全部 0 MiB / 0 %** |
| 端口 | 8081 空 |
| 磁盘 | `/mnt/nvme` 3.5 T，可用 1.7 T |

---

## 2. ⚠️ 基线已过期（开跑前必须重冻）

`build-rewrite/BASELINE-FROZEN.json` 记录的是：

| 字段 | 冻结值 | 当前实际 | 结论 |
|---|---|---|---|
| `git_head` | `7c626536` | `e8ec8316` | **不一致** |
| `library_sha256` | `8f8a9c4aa6353e98d02cb2605a11274a863d00534df6d705c56baae1b7b558dc` | `7125db99b4d6…6792c` | **不一致** |
| `library_size` | 116,551,744 | 116,567,232 | **不一致** |
| `probed_at` | 2026-10-03T14:39:41 | — | 已过期 |

⇒ **`make_baseline_manifest.py --check` 现在必然报 `BASELINE MISMATCH`，任何 T2 长跑都会被合同拒绝。T2 前必须先重冻**（合同 §5 的第 3 条：manifest 必须在最后一次提交之后生成，并写到被 gitignore 的 `build-rewrite/BASELINE-FROZEN.json`，跑完再复制进 `evidence/machine-accept-20261001/`）。

---

## 3. 八条硬验收门现状（0/8）

出处：`fastllm-ssd-rewrite/evidence/machine-accept-20261001/ONE-RUN-CONTRACT.md`

| 门 | 判据 | 现状 |
|---|---|---|
| ① | 零丢点：所有 reason 的 `write_skipped` 全 0，`degraded=0`，`expected_checkpoints==durable_checkpoints` | **未取得**。历史 48 个运行出现过 `write_skipped`；147456 同点失败 7 次 |
| ② | 可持续：每检查点 `enqueue→durable` 的 p50/P95/max，判据 `μ ≤ λ/1.2` 且 **max 不超线** | **半取得**。`fix-bg-a1` 实测 median 1120.9 ms、p95 4835.3 ms、max 6147.1 ms、λ 2884.8 ms ⇒ μ/λ=0.389 过；**但"max 不超线"的"线"合同没定义**（p95/λ=1.68、max/λ=2.13），口径缺失 |
| ③ | 重启命中 ≥99%：`restore: cached=<N> all=<M>`，`N/M ≥ 0.99` | **未取得（且 driver 空盖章）**。见 §5 |
| ④ | 输出逐字节一致：H（真 SSD 命中）vs M（`--prefix_cache false`）sha256 全等 | **未取得**。`ssd_output_ab.py` 现只比文本、128 token、无 logprobs、无 H1/H2，被对抗复核判定**不充分** |
| ⑤ | 恢复字节一致：按链恢复的 KV 与写入时逐字节相同 | **未取得**。需 CPU 探针 + 冻结版本复验 |
| ⑥ | 独立审计：`测试/ssd_audit_cache_v4.py` exit=0 且 `missing_refs=0`/`orphan_leaked=0`/`catalog_journal_consistent=true`/`catalog_block_edges_checked>0` | **有证据未成门**。`fix-bg-a1` 实测 `[v4-audit] OK`：`published_refs_unreadable=0`、`orphan_leaked=0`、`catalog_journal_consistent=true`、`block_chain.catalog_block_edges_checked=2512`、`object_bytes=10,952,967,457`，耗时约 1 分钟 |
| ⑦ | 自检：`unrestorable=0` 且**非空**（取 `server.log` + `server-restart.log` 的**最后一条**） | **未取得 + 口径未定**。口径 A/B/A+B 待用户拍板；interval=256 下体检耗时见 §6 |
| ⑧ | 资源清零：无 ftllm、端口 8081 空、GPU5–9 显存归零 | **每次跑完都达成**，但需在验收轮里再取一次 |

---

## 4. 主 / 次 总表（分类标准 + 全量清单）

**分类标准**
- **主** = 不解决，功能就不成立，或八门里某一条拿不到数。
- **次** = 不影响功能成立、也不挡任何一条门；只影响速度、观测、流程、容量、文档、残留。
- **铁律：先完成功能，再修复；先主后次。**
- ⚠️ **特别提醒（上一任 AI 犯过 3 次）：读盘优化（`ObjectBytes`，下表第 20 项）是"次"，不是"主"** —— 它不挡任何一条门、也不影响功能成立（现在 18.96 s 读回，比重算快一个量级）。不要把它当"功能本体"先做。

### 4.1 主（功能 + 验收门）

| # | 事项 | 挡哪门 | 状态 |
|---|---|---|---|
| 1 | 长上下文丢点 `write_skipped reason=gpu_pin_budget`（tokens=147456 同点失败 7 次） | ① | 已改 5 项（`f3b97e92`/`1ec65ceb`/`30a85137`/`4d2b6436`/`c86c5ac3`），**未实机验** |
| 2 | 悬空引用 → 毒检查点 → `parent-adopt failed` → 整段重导（288 MiB > 预算 256 MiB） | ①③ | 已改，**未实机验** |
| 3 | 取消挖洞（块链出洞） | ①③ | `30a85137` 已改，T1e 短跑通过 |
| 4 | S1：adopt 失败回退到更旧可用父记录 | ①③ | `4d2b6436`，**未实机验**（两次试跑都没走到该路径） |
| 5 | S2：被扣下的检查点不得伪装成"已落盘" | ① | `d1494b69`，**未实机验** |
| 6 | S3：actor 认领条件放宽（取消 或 仍持 staged） | ①③ | `c5514ee4`，仅 CPU 测试触发 1 次 |
| 7 | S3b：保字节 `FlushObjects` 失败不再被吞 | ① | `98957781`，**未实机验** |
| 8 | S4 + 方案C：逐窗有界导出 + 请求生命期 keepalive | ① | `c86c5ac3`，GPU 路径**只编译通过、从未运行** |
| 9 | **取消保字节覆盖范围不足——被取消分片的字节仍会丢** | ③ | **未解决**（1d 只保证"不再发布可见却读不到的毒记录"） |
| 10 | **重启命中 ≥99%** | ③ | **从未实测**；算术见 §5 |
| 11 | 输出 H/M 逐字节一致 | ④ | **从未测**；脚本不充分 |
| 12 | 链式恢复逐字节一致 | ⑤ | **从未测** |
| 13 | 门⑦ 自检口径 + interval=256 下耗时 | ⑦ | 口径**未定** |
| 14 | `expected_checkpoints == durable_checkpoints` | ① | driver 已加判据 ⑨，未实测 |
| 15 | **256K 目标规模整链路**（额度打满场景） | 全门 | **从未测**（旧交接 §15 明写"未测"） |
| 16 | 门② "max 不超线"的"线"没定义 | ② | 口径缺失，必须在开跑前定死 |
| 17 | **门③ driver 判据只有 `cached>0` ⇒ 空盖章** | ③ | 待改（见 §5） |
| 18 | **基线重冻** | 前置 | **未做**（仍冻在 `7c626536`，见 §2） |
| 19 | 唯一一次 256k 大跑（含 H/M/compare） | 取数 | 未做 |

### 4.2 次（不挡功能、不挡门）

| # | 事项 | 状态 |
|---|---|---|
| 20 | 读盘优化：`ObjectBytes` 整条记录读 + 整条 SHA-256（见 §7） | 未做 |
| 21 | 体检在 interval=256 下约 58 min（抢 CPU/磁盘） | 未做 |
| 22 | 打点 `a4ff549b` 无效（打点位置错位） | 待回退/标注 |
| 23 | `1512e400` 记录级读缓存（实测零效果） | 待回退 |
| 24 | 看门狗 180 s 阈值 vs 256k 导入 119–127 s | 待拍板 |
| 25 | STOP-REPORT 曾写假数据（CPU%、残留进程） | 未修 |
| 26 | 验收走包装器 `evidence/tools/run_one_session.sh` | 未定 |
| 27 | 文档更新 EXPERIENCE / LIMITS / HANDOFF | 本轮已做 |
| 28 | 库指纹、AB interval 一致性 | 未做 |
| 29 | 写放大 vs 128 GiB 配额（interval=256） | 待复核（见 §8） |
| 30 | 仓库根未跟踪空文件 `64` | 未清（只可移入 `.trash/`） |
| 31 | A/B 基线 `2486388a` 缺口 | 未做 |
| 32 | 历史重建 `LiveBytes=0` 记账 | 未做 |
| 33 | 同根双实例编号重复 | 用户已定"先不动" |

---

## 5. 门③（重启命中 ≥99%）——已算清，但从未实测

**结论：interval=256 下算术达标；上一轮那个"96.85% 不达标"是压缩配置的算术产物，不是缺陷。**

- 实测规律：**`cached = floor(all / interval) × interval`**（缺口恒为"最后一个不满 interval 的尾巴"）。
  证据：`fix-bg-a1` 用 `prefix_cache_checkpoint_interval=2048`，实测 `cached=38912 = 19×2048`、`8192 = 4×2048`，日志 `candidates=19` / `candidates=4` 一一对应，`40179//2048*2048=38912`、`9034//2048*2048=8192`。
- 合同口径 `--interval 256`：`256026 → 256000` ⇒ **256000/256026 = 99.99% ≥ 99%，达标**。
- **但 driver 没有这条判据**：`测试/ssd_random_seg_acceptance.py:578` 只写 `hit_ok = cached > 0` ⇒ 96.85% 也判 `all_pass=true`。**必须在 T2 前把它改成 ≥99%，否则门③又是空盖章。**
- **从未在 interval=256 下取到过 `cached=` 数**，所以门③仍是"算术达标、实测未取"。

---

## 6. 门⑦（自检）成本与取数口径

- 口径（合同 §1 ⑦ 已修正）：SELFCHECK 只在**进程内 store 首次创建**时打印一次 ⇒ 首启那行必然是 `checkpoints=0` 的空检查，**真实覆盖来自重启阶段的 `server-restart.log`**，必须取 `server.log` + `server-restart.log` 的**最后一条**；`checkpoints=0` 或 `SELFCHECK-COVERAGE` 显示 `PARTIAL` 一律不得判 PASS。
- 成本实测：`mark-a1`（58 个检查点 / 11 GB store）自检 **200.7 s**，`load_progress` 每 8 个检查点一跳（13099/35199/47971/63689/90238/112955/170195 ms）⇒ 约 **3.46 s/检查点**。
- 外推【算术】：合同口径 interval=256、目标 256000 token ⇒ **约 1000 个检查点 ⇒ 约 58 min**，且在后台与验收跑抢 CPU/磁盘。
- **待拍板口径 A / B / A+B**：
  - A：写时校验 + 开机轻量检查 + 离线深审（`ssd_audit_cache_v4.py`，11 GB 约 1 分钟，已能给出 `published_refs_unreadable=0`/`orphan_leaked=0`/`catalog_journal_consistent=true`）；
  - B：口径不变，把体检改成单遍扫完（去重 + 不重复读同一条记录）；
  - A+B（历史推荐）。

---

## 7. 读盘路径的确定事实（属次项 #20，但数字已钉死）

**这些是实测 + 代码可查，不是推断：**

- v4 模式下 `DiskPrefixCache::ReadSession::Load()`（`src/utils/disk_prefix_cache.cpp:1839-1901`）第 1848 行调 `v4->Load(key,id,objects,…)`，**把整条链的全部对象一次性取回内存**（`:1852`；`:1870` 原注释"块对象已由 Load 一并取回"）。
- `ReadSession::ReadMany()`（`:1910-1937`）在 v4 模式下从 `state->v4Objects` **内存**取（`:1917`），**不碰盘**。
- `ReadSession::Load()` **不增加** `state->read`（全仓自增点只有 `:1933`/`:2028`/`:2113`，都在 Read* 内）。
- 所以：`server-restart.log` 里 `loaded: … read_bytes=1396420608` 是**内存投递量**，对应 `state_ms+kv_ms`；**它不是磁盘读字节**。
- 磁盘读全部在 `load_ms`（`src/models/qwen3_5_persistent.inc:2601-2602`，`tLoad = reader.Load()` 之后）里，**日志没有打印它的字节数**。
- 读盘机制（代码）：`Impl::ObjectBytes`（`:3492`）→ `V4ReadRecordCached`（`:2362`）→ `V4ReadRecord`（`:2331-2347`）：**读整条 `physicalBytes` 记录（OBJECT_BATCH 上限 16 MiB）+ 对整条 payload 做 SHA-256**。

**实测/算得的数字（`fix-bg-a1` 单轮）**

| 项 | 值 | 来源 |
|---|---|---|
| 库总量 | 10,959,822,848 B | `control.log` |
| `objects` 表 | 5104 条 / 10,952,967,457 B；kind1 KV 分片 4582 条 / 10,930,946,048 B；kind5 块元数据 464 条 / 21,196,409 B；kind4 状态 58 条 / 825,000 B | catalog 只读查询 |
| 每检查点增量 | **恒定 188,840,239 B**（interval=2048） | `v4-store-cum live_bytes` 三次相减 |
| 每 token | **92,207 B** | 算术 |
| B 链规模 | 38,912 token / 152 块 / 19 检查点 | `blocks` 表 `max(token_end)=38912`、`max(block_index)=151`；日志 `candidates=19` |
| B 链需读字节 | **≈3.59 GB** | 92,207 × 38,912 |
| 实测耗时 | `load_ms = 17,525.8` ms | `server-restart.log:134` |
| ⇒ 读侧有效速度 | **≈205 MB/s** | 算术 |
| 同一块盘顺序读 | **2,300 MB/s** | EXPERIENCE.md（O_DIRECT 实测） |
| 同一份代码的 SHA-256 | **594 MB/s** | `server.log` `object_verify_ms=318.6/180MiB` |
| 理论下限 | **1.6 s（只算读）/ 6.0 s（读+校验）** | 算术 |

**机制量化**：平均记录 10.96 GB ÷ 1334 条 OBJECT_BATCH = **8.2 MB**；平均对象 10.96 GB ÷ 5104 = **2.1 MB** ⇒ **约 3.9× 读放大**；放大后字节 ÷ 594 MB/s ≈ 17–24 s，**与实测 17.53 s 吻合**。

**诚实边界**：这 17.53 s 是在**后台自检并发**下测的（`server-restart.log:133` 的 `selfcheck_load_progress checked=8 elapsed_ms=12704` 落在同一窗口）⇒ 205 MB/s 是**下限**，结论方向不变。

**改法（次项）**：`ObjectBytes` 改为按 `objects` 表的 (offset, bytes) **定点 pread** + 只校验对象自身 digest；整条记录校验只留在离线审计。预期 `load_ms` 17.5 s → 1.6–6.0 s，重启重放 20.6 s → 4.7–9.1 s。
**注意**：`ObjectBytes` 被读路径、自检、发布/重建路径**共用**，改动影响面大，必须走 T0 `disk_prefix_store_test` + T1 短跑回归。

---

## 8. 容量与写放大（次项 #29）

- 每 2048 token 恒定写 188,840,239 B ⇒ **92,207 B/token**。
- 合同口径 interval=256、目标 256000 token ⇒ 主链约 **23.6 GB**；加上 lane A/C 的独立前缀，总量远小于 128 GiB 配额。
- ⚠️ **旧审计遗留的错误说法**：`EXPERIENCE.md` 里"T2 约 1000 检查点 × 189 MB ≈ 189 GB"是**把"每 2048 token 的增量"当成"每检查点固定开销"**，属重复计数。189 MB 是 **2048 token** 的增量；interval=256 时每检查点增量应为约 23.6 MB。**开跑前应用 catalog 实测复核，不要沿用 189 GB。**

---

## 9. 已修未验 / 未解决（最要紧的两句）

- **已修但从未在真机跑过**：S1、S2、S3、S3b、S4 + 方案C 的 GPU 路径（`.inc`）**只编译通过**；基线仍冻在 `30a85137`，**T2 前必须重冻**。
- **仍未解决**：被 `CancelOldestPending` 丢弃的分片**字节仍会丢**。现有修复只保证"不再发布可见却读不到的毒检查点"，**门①（write_skipped=0）与门③（命中≥99%）都必须靠 T1/T2 实测**。

---

## 10. 纪律与红线（必须遵守）

### 10.1 用户明令（强制）
1. **跑前必须先判定"本次要验证的东西能否提前复现"**，判定结论与依据必须写在当轮汇报里。
   - **T0** = store 级探针，无 GPU、秒级：`evidence/tools/cancel_publish_probe.cpp` + `cancel_publish_probe.build.sh`（用法 `bash evidence/tools/cancel_publish_probe.build.sh && ./build-rewrite/cancel_publish_probe <全新目录>`，探针拒绝复用已存在目录）。
   - **T1** = 压缩配置短跑，1–2 分钟：`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=2~16` + `FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL=256` + `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB` 压小。**死点前移公式：死点 token = 预算 MiB × 512**（出处 `EXPERIENCE.md`）。
   - **禁止**为调试/定位/回归去跑 147456 / 256000 长跑。
   - **T2（真实配置完整跑）只允许一次**；失败先回 T0/T1 定位，不许直接再跑 T2。
2. **停机三触发**（哪个先到就在那一刻停）：①拿到关键数据（`compare rc=`）；②任何 `write_skipped`；③零进展挂起（看门狗，默认 N=180 s）。
   动作：只对**自有** PID 按进程树发 SIGTERM（不用 SIGKILL、不用 pkill）→ 核对 `pgrep -x ftllm` 与 GPU5–9 显存 → 写 STOP-REPORT。
3. **禁一切删除命令**；只能移入 `.trash/<日期>/`，且须单独批准。
4. **禁碰其他 fastllm 项目/进程/环境**（`fastllm/`、`fastllm-ab-ref/`、`fastllm-tp5-pp2/`、`1Cat-vLLM/`、`vllm/`、`sglang/`、`Strata/` 一律不碰）。
5. **编译纪律**：`-j36`；只 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）；同一 build 目录同一时刻只允许一个 make；编译不与 GPU 测量重叠。
6. **实机跑必须用解释器** `/home/sy/miniconda3/envs/fastllm5/bin/python3`（`evidence/tools/run_one_session.sh:23`）；实机跑必须经 `run_one_session.sh` 包装器，否则 `main.log`/`watchdog.log` 缺失、证据集不完整。
7. **每次实机跑必须"看门狗 + Harness 哨兵"在岗**。
8. 未验证不许说"已验证"；推断必须标注；失败/无进展必须如实报。

### 10.2 清单文件（项目根 `/mnt/nvme/LLM/0925/`）
- `DATA_PROTECTION.md`：`/mnt/nvme/Qwen/`、`/mnt/nvme/z-lab/` 为 **ABSOLUTE**（永不删改）；`fastllm-ssd-rewrite/evidence/`、`测试/`、`fastllm-ssd-rewrite/test/`、`build-rewrite/ssd-throughput-v4/` 为 **FROZEN**。
- `LIMITS.md`：**本轮检查过，无新增放宽**（现有 3 条：一次性产物清理、补救性重跑、自有卡死进程可升级 SIGKILL）。
- `EXPERIENCE.md`：只追加；行动前先 `grep` ERR 类避开既往错误。

---

## 11. 关键命令（可直接重放）

```bash
# 编译（SM75 / 36 线程；同 build 目录一次一个 make）
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite
cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..
make -j36 fastllm_tools
# 校验：日志出现 [100%] Built target fastllm_tools；grep -ci 'error:' <log> == 0

# T0 store 级探针（无 GPU、秒级）
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite
bash evidence/tools/cancel_publish_probe.build.sh && ./build-rewrite/cancel_publish_probe <全新目录>

# CPU 单测
./build-rewrite/disk_prefix_store_test

# 独立审计（只读，11 GB 约 1 分钟）
/home/sy/miniconda3/envs/fastllm5/bin/python3 测试/ssd_audit_cache_v4.py <store 目录>

# 基线冻结 / 复核
python3 evidence/tools/make_baseline_manifest.py --library <abs .so> --repo <abs worktree> \
    --out build-rewrite/BASELINE-FROZEN.json --cpu-green
python3 evidence/tools/make_baseline_manifest.py --check ...   # 一致 → BASELINE OK(rc=0)

# 八门汇总
python3 evidence/tools/extract_verdict.py --tag <tag> ...
```

---

## 12. 待用户拍板（阻塞对应工作）

| # | 拍板项 | 阻塞 |
|---|---|---|
| 1 | 门⑦ 口径：A / B / A+B | 门⑦、T2 时间表 |
| 2 | 门② "max 不超线"的"线"定几 | 门②判定 |
| 3 | 看门狗 180 s 是否维持（256k 导入实测 119–127 s） | T2 是否会被误杀 |
| 4 | `--interval 256` 写放大是否接受（应用 catalog 实测复核，勿沿用 189 GB） | T2 配置 |
| 5 | `a4ff549b` / `1512e400` 退不退 | 提交整洁度 |
| 6 | 停机 exit code（`shutdown_exit_code=-15`）是否人工判定 | 门①口径 |
| 7 | 门③ driver 判据是否由 `cached>0` 改为 `≥99%` | 门③是否有效 |

---

## 13. 下一步（按主/次，先主后次）

1. **重冻基线**（§2）——T2 的前置，无争议。
2. **改 driver 门③判据**（§5）——否则门③空盖章。
3. **用 T1 压缩短跑把"长上下文丢点"提前复现**，逐条验主表 1–9 的写/发布路径修复（`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB` 压小 + interval=256，1–2 分钟；死点 token = 预算 MiB × 512）。
4. 主表 10–17 的取数（命中 ≥99%、H/M 字节、链式恢复字节、门⑦口径）。
5. 冻结 → **唯一一次 256k 大跑**（含 H/M/compare）→ 取八门。
6. 次表 20–33 最后收拾（读盘优化、体检、打点回退、看门狗、文档、卫生）。

---

## 14. 未完成 / 未做（交接时必须交接的两张单）

**未完成**：主表 #1–#19 全部。
**未做**：次表 #20–#33 全部。

---

*本文件由 2026-10-04 交接轮生成。所有数字均可在文中所引日志/表/代码行复核；凡未能复核处已标注【推断】。*
