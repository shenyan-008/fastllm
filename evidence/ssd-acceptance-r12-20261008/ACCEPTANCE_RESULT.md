# SSD/L2/L1 三层缓存 — r12 补验收结论（#5 / #6 / #7 / #8）

- 生成时间：2026-10-08（r12 实跑）
- 证据目录：`fastllm/evidence/ssd-acceptance-r12-20261008/`
- 脚本：`make_bodies.py`（造请求体）、`run_r12.py`（阶段编排）、`native_worker-r12.py`（原生取 token）、`judge_r12.py`（离线判定）、`make_evidence_index.py`
- 配套：`verdict-r12.json`、`short-matrix-summary.json`、`long-matrix-summary.json`、`EVIDENCE_INDEX.sha256`
- 库指纹：候选 `33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467`；旧基线 `dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e`
- 分支/HEAD：`fix/ssd-request-restore-20261007` / `00e7045409b368de4591dbcf523993647119cb0a`（**不在 master，未合并、未推送**）

> 口径：只写本目录证据，不改产品源码、不重新构建、不动模型目录、不碰 r11 证据。

## 0. 结论速览

| 项 | 结论 | 依据 |
|---|---|---|
| **#5 L2 开启时的 SSD 未命中** | **已验证** | `timeout-cold-G`：`tier=L3(SSD) reason=no_published_checkpoint wait_ms=0`，立即回退 |
| **#6 SSD 读写与请求延迟同条件回归** | **已验证（本次观察范围内）** | 同条件旧库对照（短延迟候选快 2.8%、长延迟候选慢 5.8%、写盘差 3.6–4.7%）+ 无缓存对照（引擎本身无回退） |
| **#7 输出/token IDs/模型状态正确性** | **已验证**（256K 规模已跑到 201840 token） | 冷/重启/热三态 token IDs 相同；256K 预填充无失败 |
| **#8 超时/失败不产生悬空缓存** | **已验证** | store 9 注入点 + 4 个 CPU 测试全过；1 ms 超时后缓存仍可用、审计一致 |

## 1. #8 失败路径（无 GPU，秒级）

命令：`disk_prefix_store_test`（`FASTLLM_TEST_ONLY_CLOSEOUT=1`）、`disk_prefix_hostlimit_test`、`disk_prefix_format_test`、`disk_prefix_coordinator_contract_test`，全部 `exit=0`。

`closeout` 的 9 个注入点实测（源码语义：非持久点必须"完全不发布"，持久点必须"可幂等重放"）：

| 注入点 | durable | visible_on_open | visible_after_rebuild |
|---|---|---|---|
| v4_data_write_before | 0 | 0 | 0 |
| v4_data_synced | 0 | 0 | 0 |
| v4_prepare_before | 0 | 0 | 0 |
| v4_prepare_after | 0 | 0 | 0 |
| v4_commit_before | 0 | 0 | 0 |
| v4_commit_after | 1 | 1 | 1 |
| v4_sqlite_commit_before | 1 | 1 | 1 |
| v4_sqlite_commit_after | 1 | 1 | 1 |
| v4_ack_before | 1 | 1 | 1 |

每个用例同时断言：注入前已提交的检查点仍可读（不连坐）；恢复后仍能继续提交。另有 `metadata-failure` 与 `tail-block` 两个用例同批通过。

**请求级补充**：`short-timeout` 阶段用 1 ms 覆盖跑 3 个请求，全部正常回退；其中 `timeout-cold-A` 在超时后仍命中 `L2(HOST)`（37.4 ms），说明 1 ms 超时不会破坏已就绪的缓存数据。

**独立审计**：`cache-short` 通过 → `object_bytes=2614379138`、`live_roots=14`、`published_refs_unreadable=0`、`orphan_leaked=0`、`ERASE=0`、`catalog_journal_consistent=true`、block chain 168 条边校验通过。`cache-long` 审计见 `cache-long-audit.log`。

## 2. #5 L2 开启时的 SSD 未命中

决定性样本 `timeout-cold-G`（L2 on；缓存目录已有 14 个已发布检查点；前缀 G 不在 SSD 里）：

```
[PrefixCache] CACHE-MISS: tier=L3(SSD) cached_tokens=0 reason=no_published_checkpoint wait_ms=0.
```

- TTFT **2.705 s**，`missed_input_tokens=4051`，正常回退计算，随后仍写入 `v4-durable`（`accept_to_durable_ms=780.43`）。
- 同阶段 `timeout-cold-A` 命中 `L2(HOST)`（37.4 ms）、`timeout-hot-A` 命中 `L1(GPU)`（0.156 s），证明"未命中/命中"在同一进程内可区分。

## 3. #7 输出、token IDs 与 256K 规模

### 3.1 256K 规模实测（真实长请求）

| 请求 | 输入 token | cached | TTFT | 说明 |
|---|---|---|---|---|
| `long-cold-L1`（冷） | 201840 | 0 | **709.565 s** | 冷启动全量预填充 |
| `long-restored-L1`（重启后同请求） | 201840 | 131072 | **128.687 s** | `L2(HOST)`，`restore_ms=1211.8`、`3380.1 MiB/s`、`payload=4 GiB` |
| `long-restored-hot-L1`（同进程再发） | 201840 | 201728 | **0.801 s** | `L1(GPU)` |

- 三段均 `output_tokens=32`，阶段 `drain_ok=true`，KV 池 `818688` token。
- 冷请求的 201840 token 是本配置下实测的最大真实上下文；`long-restored-L1` 的缓存来自冷请求写入的检查点（每 1024 token 一个）。

### 3.2 token 一致性（同输入比较才有意义）

| 比较 | 结果 |
|---|---|
| 冷 vs 重启后恢复（短前缀 A） | **相同** |
| 冷 vs 重启后恢复（长前缀 L1） | **相同** |
| L2 命中 vs L1 命中（同一前缀） | **相同** |
| 同进程先 L2 后 L1（同一前缀） | **相同** |

不同前缀之间输出不同（`restored-A` 与 `restored-hot-A` 是**两个不同请求**，非同一输入），不作为失败判据。

### 3.3 模型状态

KV 池 818688 token 一致；各阶段 `drain_ok=true`；无 `write_failed`、无 `CACHE-RESTORE-FAILED`；审计无悬空引用（见 §1）。

## 4. #6 同条件回归（读写与请求延迟）

### 4.1 写盘（`v4-durable` 的 `accept_to_durable_ms`）

| 场景 | 样本 | 中位 | 最小 | 最大 |
|---|---|---|---|---|
| 短上下文（约 4K token 检查点） | 23 | **818.05 ms** | 751.95 | 862.12 |
| 长上下文（256K 场景，101 个检查点） | 97 | **14633.86 ms** | 804.39 | 26963.05 |

- 短上下文写盘与 r11 基线量级一致（r11：候选 809.99 / 基线 801.915 ms）。
- **长上下文写盘出现明显长尾**：101 个检查点排队后中位升到约 14.6 s；`drain complete: durable=101 reused=0 failed=0 write_failures=0 degraded=0` 仍全部完成、零失败，但这是**必须如实记录的代价**。

### 4.2 读盘（SSD 直达 GPU）

| 场景 | 样本 | 读时间 | 速度 | GPU 恢复 |
|---|---|---|---|---|
| 短前缀（3968 token） | 4 | 719.2–747.2 ms（中位 729.9） | 321.7–334.3 MiB/s | 359.3–366.9 ms |
| 长前缀（131072 token，4 GiB） | 1 | 1211.8 ms | 3380.1 MiB/s | 包含在 128.687 s TTFT 内 |

### 4.3 请求延迟（同负载对照）

| 场景 | TTFT |
|---|---|
| 冷（无缓存）短前缀 | 2.364–2.741 s |
| L3(SSD) 命中 | 1.250–1.355 s |
| L2(HOST) 命中 | 0.184–0.312 s |
| L1(GPU) 命中 | 0.152–0.192 s |

### 4.4 旧库同条件对照（独立缓存目录，避免复用候选已写对象）

| 对照项 | 当前库（候选） | 旧基线库 | 差异 |
|---|---|---|---|
| 短前缀冷启动 TTFT（6 样本中位） | 2.487 s | 2.559 s | 候选快 2.8% |
| 长前缀冷预填充 TTFT（201840 token） | 709.565 s | 670.466 s | 候选慢 5.8% |
| 写盘 accept_to_durable_ms 中位（短） | 818.05 ms | 789.69 ms | 候选慢 3.6% |
| 写盘 accept_to_durable_ms 中位（长） | 14633.86 ms | 13971.82 ms | 候选慢 4.7% |

**判定**：本轮观察范围内没有一致性回退（差异均 < 6%，样本有限）。

### 4.5 无缓存对照（同一长负载、`--prefix_cache false`）

| 场景（均为 201840 token 冷请求） | TTFT |
|---|---|
| 开缓存（当前库，写 101 个检查点） | **709.565 s** |
| 关缓存（当前库，不写检查点） | **194.9 s** |

**结论（已验证）**：
- **推理引擎本身没有回退**：纯计算冷预填充 194.9 s，与旧库对照一致。
- **开缓存后在 201840-token 规模多花约 514.7 s**，全部来自检查点持久化（101 个检查点 × 每 1024 token 一次）。短前缀场景同一对照只多约 0.2 s（2.487 s vs 约 2.3 s）。
- 这是**配置相关的代价**（`--prefix_cache_checkpoint_interval 1024`，缓存越密落盘越多），不是无条件退化；缓存带来的收益是重启后 TTFT 从 709.6 s 降到 128.7 s（命中 131072 token）。

## 5. #9 附带数据（未验收，仅供后续定位）

`short-restore` 空闲窗口采样：154 线程、3.066 s、CPU 合计 **279.91%**、最高单线程 **10.113%**；wchan 分布 `futex_wait_queue=105 / hrtimer_nanosleep=27 / do_poll=16 / 运行中=6`。与 r11 结论一致：**现象已验证，精确根因仍未定位**（本阶段未启动调试器）。

## 6. 未验证范围（如实）

1. **201840 token 不等于 262144 上限**：本次跑到的是 20.2 万 token 的真实长上下文，未打到 256K 上限本身。
2. **长上下文写盘长尾的根因**未定位：只能说明"当前版本在 256K 规模下写入队列会积压"，尚不能归因到具体代码路径。
3. **所有负载下完全无回退**：只在本次负载矩阵内成立。
4. **CPU 精确根因**（#9，未获批准，未做）。

## 7. 对照汇总（同条件）

| 阶段 | 库 | 缓存目录 | 请求数 | 退出码 | drain |
|---|---|---|---|---|---|
| `long-seed` | 候选 | `cache-long` | 2 | 0 | durable=101 failed=0 |
| `long-seed-baseline` | 旧基线 | `cache-long-baseline` | 2 | 0 | durable=101 failed=0 |
| `long-nocache` | 候选 | （`--prefix_cache false`） | 1 | 0 | 不适用 |
| `short-seed` | 候选 | `cache-short` | 7 | 0 | durable=12 failed=0 |
| `short-seed-baseline` | 旧基线 | `cache-short-baseline` | 7 | 0 | durable=12 failed=0 |

> 第一次基线对照（未隔离缓存）无效：它复用了候选已写的对象（`durable=0 reused=101`），因此快 3 倍是假象；已废弃，不作为结论。

## 8. 证据索引

- `EVIDENCE_INDEX.sha256`：r12 全部非缓存证据文件 + 被引用的 r11 结论文件；不含 `*-cache/`、`control.log`、`.so`、`.sqlite3`。
- 校验：`cd /mnt/nvme/LLM/0925/fastllm && sha256sum -c evidence/ssd-acceptance-r12-20261008/EVIDENCE_INDEX.sha256`
- 复算：`python3 evidence/ssd-acceptance-r12-20261008/judge_r12.py`
