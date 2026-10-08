# SSD/L2/L1 三层缓存 — 整体验收结论（r11 离线收口）

- 生成时间：本文件由离线收口生成（**未启动服务、未重跑测试、未修改产品源码、未重新构建**）
- 证据目录：`fastllm/evidence/ssd-overall-acceptance-20261008-r11/`
- 生成脚本：`make_overall_reports.py`（只读证据 → 生成 `verdict.json` / `tier-summary.json` / `timeout-comparison.json` / `EVIDENCE_INDEX.sha256`）
- 配套文件：`verdict.json`（机读结论）、`tier-summary.json`（层级命中明细）、`timeout-comparison.json`（超时对比）、`EVIDENCE_INDEX.sha256`（106 个证据文件指纹）

## 0. 阅读约定

本文严格区分三类陈述：

| 标记 | 含义 |
|---|---|
| **已验证** | 有本次实际读取的证据文件 / 日志 / 数值支撑，可复核 |
| **推断** | 有证据指向但无完整证明（例如源码强关联、单样本外推），不等同结论 |
| **未验证** | 本轮矩阵或现有证据没有覆盖，不能宣称通过 |

**总体结论（推荐写法，本文采用）：**

> 缓存功能验收通过（覆盖既有 8K/5K 证据和 r11 小规模确定性矩阵）；256K 全量性能与 CPU 根因仍属于未验证范围，因此不能宣称整机所有场景完全验收通过。

即：**不是"所有场景全部通过"。**

## 1. 代码与库指纹（已验证）

| 项目 | 值 |
|---|---|
| 仓库 | `/mnt/nvme/LLM/0925/fastllm` |
| 当前分支 | `fix/ssd-request-restore-20261007` |
| 当前 HEAD | `00e7045409b368de4591dbcf523993647119cb0a` |
| master | `0ac6b7f4a9bca91e8e97038133fa95f740984080` |
| 候选库 | `build-master-7541-sm75-unit-20261007/tools/ftllm/libfastllm_tools.so` |
| 候选库 SHA256（实测复核一致） | `33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467` |
| 旧基线库 | `evidence/ssd-request-restore-build-4d054984-20261008-r1/baseline/libfastllm_tools.so` |
| 旧基线库 SHA256（实测复核一致） | `dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e` |
| 候选库 sm75 构建目录 | `build-master-7541-sm75-unit-20261007` |

**已验证**：当前修复位于 `fix` 分支，**不在 master，未合并、未推送**。master 仍为 `0ac6b7f4…`，本分支领先 master 12 个提交。

**现状（已验证）**：核对时 `ftllm` 进程数 = 0，8080 端口无监听，**没有服务、没有监控进程在运行**。

## 2. 验收矩阵口径（已验证）

- 来源：`settings.json` / `PLAN.md`
- 模型：`/mnt/nvme/Qwen/Qwen3.8-27B-FP8`，`--tp 0,1,2,3`，`--kv_cache_dtype fp8_e4m3`，`--max_context_length 262144`，`--speculative_algorithm dflash`
- 缓存配置：`--prefix_cache true`、`--prefix_cache_storage_version 4`、`--prefix_cache_disk_gb 256`、`--prefix_cache_restore_policy auto`、`--prefix_cache_restore_timeout_ms 100000`、`--prefix_cache_l2 on`、`--prefix_cache_l2_gb 4`、`--prefix_cache_checkpoint_interval 1024`、`--prefix_cache_checkpoint_jobs 2`
- 请求规模：四个 5332-token 前缀 + 300-token 确定性输出（`do_sample=false top_k=1 temperature=1 repeat_penalty=1 enable_thinking=false`）
- `settings.json` 自述：`sample_scope = "四个5332-token前缀和300-token确定性输出；小规模验收，不等价256K全量负载"`

**已验证**：本矩阵是**小规模确定性矩阵**，**不是 256K 全量压力**。

## 3. 五阶段执行结果（已验证）

| 阶段 | 退出码 | 状态 | 请求数 | drain_ok | 库 SHA256（ready 记录） |
|---|---|---|---|---|---|
| baseline-seed | 0 | FINISHED | 5 | true | `dbb4d060…`（旧库） |
| candidate-seed | 0 | FINISHED | 5 | true | `33fd626e…`（当前库） |
| candidate-restore | 0 | FINISHED | 5 | true | `33fd626e…` |
| candidate-timeout | 0 | FINISHED | 5 | true | `33fd626e…` |
| baseline-restore | 0 | FINISHED | 5 | true | `dbb4d060…`（旧库） |

- 五个阶段 `exit_code` 均为 **0**，`native_error` 均为 `null`，无请求失败。
- 每个请求实际生成 **300 个 native token IDs**（25 个请求全部为 300）。
- 五阶段日志中 `write_failed` = 0、无 drain timeout、无 `CACHE-RESTORE-FAILED`。

## 4. 逐条验收判据

### 4.1 功能层级命中 — **已验证通过**

| 层级 | 证据 | 关键数值 |
|---|---|---|
| L1(GPU) | `candidate-restore` restored-hot-A、`candidate-seed` hot-A、`candidate-timeout` restored-hot-A | `tier=L1(GPU)`，`cached_tokens=5248`，`gpu_restore_ms=0.0` |
| L2(HOST) | `candidate-restore` restored-C/D、`candidate-timeout` restored-A/D | `tier=L2(HOST)`，`cached_tokens=5248`，`ssd_copies=0`，恢复 47.3 / 54.0 ms（r11） |
| L3(SSD) | `candidate-restore` restored-A/B | `tier=L3(SSD)`，`cached_tokens=5248`，`ssd_copies=5248` |

### 4.2 SSD 直达 GPU（不强制经过 L2）— **已验证通过**

`candidate-restore` restored-A/B：

```
[Prefix SSD] CACHE-HIT: tier=L3(SSD) cached_tokens=5248 gpu_adopted=1 ssd_copies=5248
  host_components=0 gpu_components=7 ssd_components=7
  read_ms=905.8 speed_mib_s=309.8 gpu_restore_ms=437.7 total_ms=1343.8
[Prefix SSD] CACHE-HIT: tier=L3(SSD) cached_tokens=5248 gpu_adopted=1 ssd_copies=5248
  host_components=0 read_ms=922.7 speed_mib_s=304.1 gpu_restore_ms=408.9 total_ms=1331.9
```

- **已验证**：`gpu_adopted=1`、`ssd_copies=5248`、`host_components=0` → 恢复路径为 SSD→GPU，未经 L2。
- **验证范围说明**：这是**单阶段 2 个样本**的结果；更早的 r10 证据另有一条 `read_ms=900.8 speed_mib_s=311.5`（见 §7）。

### 4.3 L1 → L2 溢出（spill）— **已验证通过**

- r11 `candidate-restore` restored-C/D 与 `candidate-timeout` restored-A/D：
  `[PrefixCache] spill restore: tokens=5248 copies=5248 want_pages=41 background=0 ssd_copies=0.`
  随后 `CACHE-HIT tier=L2(HOST)`，`host_components=7`、`ssd_components=0`。
- 更早 r8 短测（L2-on）：回访 A `cached=6912 missed=36`、`spill restore … ssd_copies=0`、`CACHE-HIT tier=L2(HOST)`、恢复约 64.6 ms、输出正文 OK。

**已验证**：L2 承载的溢出恢复成立。

### 4.4 SSD 命中时等待，默认上限 100 秒 — **已验证**

- `candidate-restore` deployed 与 effective 参数均为 `--prefix_cache_restore_timeout_ms 100000`。
- 命中日志：`request-restore-begin: … tier=L3(SSD) candidate_tokens=5248 timeout_ms=100000 route=SSD_to_GPU.`

**验证范围说明（如实）**：本轮验证的是**该次部署参数为 100000 ms 且被实际使用**。脚本/CLI 里"默认值是否恰为 100000"未在本轮矩阵单独复测，标为**未验证**。

### 4.5 用户显式指定等待参数时优先级最高 — **已验证**

`candidate-timeout` 阶段：

- 部署参数仍为 `--prefix_cache_restore_timeout_ms 100000`；
- worker **有效参数**覆盖为 `1`；
- 日志实际使用：`request-restore-begin: … timeout_ms=1 route=SSD_to_GPU.`、`CACHE-MISS … wait_ms=1.5 …`。

**已验证**：显式参数覆盖部署/默认值，实际生效值为 1 ms。

**重要提醒**：**1 ms 是 candidate-timeout 阶段刻意覆盖的有效参数，不是产品默认值。**

### 4.6 SSD 未命中不等待，立即回退计算 — **已验证通过**

- `candidate-seed` 冷请求：`CACHE-MISS: tier=L3(SSD) cached_tokens=0 reason=no_published_checkpoint wait_ms=0.`（`cached=0`、`missed=5356`）。
- 更早 r4（L2-off）：HTTP 200、`cached=0`、`missed=67`、`CACHE-MISS … wait_ms=0`，正常回退计算。
- 1 ms 超时：`reason=ssd_restore_timeout fallback=compute`，请求正常完成。

### 4.7 1 ms 超时回退 — **已验证通过**

`candidate-timeout` restored-B/C：

```
[Prefix SSD] request-restore-begin: … tier=L3(SSD) candidate_tokens=5248 timeout_ms=1
[Prefix SSD] request-read-complete: … bytes=14223/14223 total_state=incomplete read_ms=1.2 result=failed.
[PrefixCache] CACHE-MISS: tier=L3(SSD) reason=ssd_restore_timeout wait_ms=1.5 fallback=compute.
```

- 两个请求均正常回退计算（`cached_input_tokens=0`、`missed_input_tokens=5356`、各 300 token 输出、HTTP 正常）。
- 后续请求仍成功：restored-D 走 L2 HOST 命中（60.0 ms），restored-hot-A 走 L1 GPU 命中。
- **已验证**：`timeout-comparison.json` 中 `timeout_fallback_observed=true`、`later_requests_still_succeeded=true`。

### 4.8 SSD 后台写入与持久化 — **已验证通过**

| 阶段 | durable checkpoint | failed | write_failures | drain / shutdown |
|---|---|---|---|---|
| baseline-seed | 12 | 0 | 0 | `drain complete: durable=12 reused=0 failed=0 write_failures=0 degraded=0` + `write-shutdown: admitted=12 terminal=12 … workers=4` |
| candidate-seed | 12 | 0 | 0 | `drain complete: durable=12 reused=0 failed=0 write_failures=0 degraded=0` + `write-shutdown: admitted=12 terminal=12 … workers=4` |

- **已验证**：后台写入在请求结束后仍完成落盘（drain + shutdown 均干净）。
- 写盘耗时（`accept_to_durable_ms`，各 12 样本）：baseline 中位 **801.915 ms**（754.22–1076.49），candidate 中位 **809.99 ms**（752.39–1064.54）。
  → **本次观察**未出现一致性回退；**样本很小（各 12），不能外推"所有负载绝对无回退"**（该更强命题为**未验证**）。

### 4.9 独立离线缓存审计 — **已验证通过**

`baseline-cache` 与 `candidate-cache` 均 `[v4-audit] OK`：

| 目录 | OBJECT_BATCH | PREPARE | COMMIT | ERASE | objects | object_bytes | live_roots | published_refs_unreadable | orphan_leaked |
|---|---|---|---|---|---|---|---|---|---|
| baseline-cache | 260 | 12 | 12 | 0 | 932 | 2148081156 | 12 | 0 | 0 |
| candidate-cache | 260 | 12 | 12 | 0 | 932 | 2148081156 | 12 | 0 | 0 |

两侧 `catalog_journal_consistent=true`、`orphan_absent_from_catalog=true`、block chain 检查通过（`route_b_roots=12, blocks_checked=180, catalog_block_edges_checked=180`）。

### 4.10 可观测性（缓存命中字段必须显示）— **已验证**

命中行包含：token 数、层级、读取时间、读取速度、GPU 恢复时间、总时间、组成部分；未命中行包含 reason / wait_ms / fallback。示例：

```
[Prefix SSD] CACHE-HIT: tier=L3(SSD) cached_tokens=5248 candidate_tokens=5248 requested_tokens=5356
  input_tokens=5356 need_recompute=108 gpu_adopted=1 ssd_copies=5248 verified_payload_bytes=294266980
  read_ms=905.8 speed_mib_s=309.8 gpu_restore_ms=437.7 total_ms=1343.8
  required_components=7 gpu_components=7 host_components=0 ssd_components=7.
```

### 4.11 输出正确性 — **当前小规模确定性样本已验证**

跨阶段 `token_ids` 逐个比对（`token_determinism`，全部 17 组对比为 `true`）：

- 当前库冷/热请求 vs 旧库冷请求：token IDs 相同；
- `candidate-restore`（重启后）与 `candidate-seed` 对应请求：token IDs 相同；
- `candidate-timeout`（含 1 ms 超时回退请求）与正常候选结果：token IDs 相同；
- 各阶段 `text_sha256` 一致（A `3a128477…`、B `c4f84e5f…`、C `1ce25783…`、D `2aa692a8…`）。

**未验证**：256K 全量压力下的输出正确性；所有负载组合下的完全无性能回退。

## 5. CPU 空闲高负载（如实分类）

### 5.1 现象 — **已验证**

来源：`candidate-restore/idle-thread-sample.json`（请求结束、持久化排空后的空闲窗口）

| 指标 | 数值 |
|---|---|
| 采样窗口 | 3.046 s |
| 线程总数 | 154 |
| 窗口内 CPU 合计 | **278.75%** |
| 最高单线程 | **10.507%**（tid 5425） |
| ≥8% 的线程数 | 26 |
| wchan 分布 | futex_wait_queue 105、hrtimer_nanosleep 26、do_poll 16、0（运行中）7 |
| 状态分布 | S 148、R 6 |

**已验证**：空闲窗口存在**明显 CPU 负载**。
**不能宣称**：已复现历史"4 线程 100%"这一精确形态（本次采样形态是 154 线程合计约 278.75%，最高单线程约 10.5%）。

### 5.2 源码相关位置 — **推断（强关联，非完整证明）**

`include/devices/cpu/alivethreadpool.h:56-77`（本次已实际读取）：

- `AliveThreadLoop::operator()` 为无任务时的持续轮询（`while (true)` 循环，无任务也不阻塞）；
- 每 65536 轮才检查一次时间（`cnt = (cnt + 1) & ((1 << 16) - 1)`）；
- 仅当间隔 `gap > 3` 秒才 `sleep_for(2000 微秒)`。

**推断**：该循环是空闲 CPU 负载的强关联来源；**这不是完整调用栈证明**，精确根因仍为**未验证**。

### 5.3 CPU 调试器 — **未验证/尚未定位**

`candidate-restore/idle-thread-stacks.log.txt`：

- 调试器（cuda-gdb `thread apply all bt 6`）退出码 **1**；
- 日志 199 行，其中 `Selected thread is running.` 仅 3 行，**以 `#` 开头的有效栈帧行 = 0**；
- 因此**没有可用线程调用栈**。

**结论**：CPU 精确根因必须标记为**未验证/尚未定位**。不得因为 cuda-gdb 启动过就宣称已定位根因。**本轮未启动新的 CPU r12 验收。**

## 6. 复用的既有证据（不重跑）

| 轮次 | 目录 | 已验证事实 |
|---|---|---|
| r3（L2-off SSD 请求级恢复） | `evidence/ssd-request-restore-restart-20261008-r3/` | 首请求实际 SSD 命中；`cached=138752 tokens`；`gpu_adopted=1`；`ssd_copies=138752`；`read_ms=22000.7`、`speed_mib_s=203.7`、`gpu_restore_ms=5185.4`、`total_ms=27189.6`（≈27.19 s） |
| r4（L2-off SSD 未命中） | `evidence/ssd-acceptance-round1-off-20261008-r4/` | HTTP 200；`cached=0`、`missed=67`；`CACHE-MISS … wait_ms=0`；正常回退计算 |
| r8（L1→L2 压力短测） | `evidence/ssd-acceptance-round2-l2on-short-20261008-r8/` | 回访 A `cached=6912`、`missed=36`；`spill restore … ssd_copies=0`；`CACHE-HIT tier=L2(HOST)`；恢复约 64.6 ms；输出正文 OK |
| r10（L2-on SSD 直达 GPU） | `evidence/ssd-acceptance-round2-l2on-restore-final-20261008-r10/` | `cached=5248`；`tier=L3(SSD)`；`gpu_adopted=1`；`ssd_copies=5248`；`host_components=0`；`read_ms=900.8`、`speed_mib_s=311.5`、`gpu_restore_ms=418.9`、`total_ms=1320.0` |

说明：**r3/r4/r8/r10/r11 是历史 evidence 目录编号，不代表实际验收次数。**

## 7. 未验证范围（必须明说的部分）

1. **256K 全量压力** — 未验证。本轮为 5332-token 前缀 + 300 token 输出的小规模确定性矩阵。
2. **所有负载下完全无性能回退** — 未验证。仅在本次观察的写盘样本内未见一致性回退（各 12 样本）。
3. **CPU 空闲高负载的精确根因** — 未验证/尚未定位（无有效线程栈）。
4. **SSD 读取/恢复性能的稳定性** — 仅少量样本（r11 2 个 + r10 1 个），未做 ≥3 次重复统计。
5. **脚本/CLI 层"默认 100 秒"与"L2 默认关闭"的默认值本身** — 本轮矩阵未单独复测；L2-off 行为仅由更早 r3/r4 覆盖。

## 8. 结论对照表

| 判据 | 结论 |
|---|---|
| L2 默认关闭 | 本轮未验证（矩阵全部 L2 on）；历史 r3/r4 覆盖 L2-off 行为 |
| L2 开启时可由部署命令指定容量，默认 4 GiB | 已验证（部署 `--prefix_cache_l2_gb 4`，有效 4.0 GiB；脚本默认值本身未复测） |
| L1 → L2 溢出 | 已验证通过 |
| SSD 命中可直接恢复到 GPU，不强制经过 L2 | 已验证通过 |
| 明确命中 SSD 时等待，默认上限 100 秒 | 已验证（本次部署与有效参数均为 100000 ms；代码默认值本身未复测） |
| 用户显式指定等待参数时以用户参数为最高优先级 | 已验证 |
| SSD 未命中不等待，立即回退计算 | 已验证通过 |
| SSD 后台并行写入仍然完成 | 已验证通过 |
| 缓存命中 token 数、层级、读取时间、速度、GPU 恢复时间在日志显示 | 已验证 |
| 不牺牲 SSD 写入速度 | 本次观察未出现一致性回退（样本小，未验证"所有负载"） |
| 不牺牲 SSD 读取速度 | 少量样本内正常（r10 ~900.8 ms / 311.5 MiB/s；r11 905.8、922.7 ms） |
| 不牺牲推理延迟 | 命中路径 TTFT 明显低于冷请求（如 L2 约 0.21–0.24 s vs 冷请求约 3.1–3.6 s，本次矩阵已验证）；全负载延迟未验证 |
| 不牺牲输出正确性 | 当前小规模确定性样本已验证（token IDs 逐个相同）；256K 未验证 |
| 记录空闲时 CPU 高负载问题 | 已验证（278.75% / 154 线程 / 3.046 s 空闲窗口） |
| 不把后台 SSD 预取说成请求命中 | 已验证：日志区分 `CACHE-HIT`（请求命中）与 `v4-durable`/`write-shutdown`（后台写入），本报告按此区分 |
| CPU 精确根因 | 未验证/尚未定位 |

## 9. 证据索引与校验

- `EVIDENCE_INDEX.sha256`：106 个证据文件（含被引用的 r3/r4/r8/r10 单文件），合计约 3.36 MiB；**不含**缓存目录（`*-cache/`）、控制日志（`control.log`）、任何 `.so`。
- 校验方式：`cd /mnt/nvme/LLM/0925/fastllm && sha256sum -c evidence/ssd-overall-acceptance-20261008-r11/EVIDENCE_INDEX.sha256`
- 复算汇总：`python3 evidence/ssd-overall-acceptance-20261008-r11/make_overall_reports.py`
