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
| ⑦ | **自检** | `FASTLLM_PREFIX_CACHE_SELFCHECK` 行 `unrestorable=0`（已发布==可恢复） | `server.log` |
| ⑧ | **资源清零** | 无 ftllm 进程、端口 8081 空、GPU5–9 显存归零 | `ss -ltnp`/`ps`/`nvidia-smi` |

## 2. 必须跑到哪个阶段（阶段清单，缺一即作废）
1. lane A 16 条 → 2. lane C 3 条并发 → 3. **lane B 累积到 ≥256,000（必须进入长上下文丢点区）** → 4. 停服（native drain）→ 5. 独立审计 → 6. 重启服务 → 7. 重放最长两条测命中 → 8. **输出一致性 H 阶段 → M 阶段 → compare**。
> 阶段 3 未进入、或阶段 6/8 未执行 ⇒ **该轮作废**，不得计为验收。

## 3. 停机触发点
- **唯一触发点**：阶段 8 的 `compare` 打印出每条请求的 sha256 对比结果之后。
- 立刻执行：SIGTERM 全部**自有** PID（验收脚本 + 服务端），等待退出（最长 180 s，仅重复 SIGTERM），确认 GPU5–9 显存归零。
- **禁止**：在阶段 8 之前因"看起来久"停机；拿到结果后再跑任何"顺手验证"。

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
