# t1-i256-a1 阶段报告（PRE-T2-PROBE；结果：失败）

> **性质**：本跑为 **PRE-T2-PROBE**（marker `t1-i256-a1-PRE-T2-PROBE.marker` 存在，内容 `PRE-T2-PROBE interval=256 final_tokens=40000 disk_gb=16 traffic=6 concurrency=3`），
> `one-session.log:3` 自述"**不替代 T2 正式验收**"。**本次未取得门③ 的可比读数，故既不写"门③ 通过"也不写"门③ 未通过"。**
> **收录标准**（用户明令「禁止落盘猜测、无可靠依据等」）：只写有来源的事实；推断显式标注并归入 §5。

## 1. 配置与结果

- 配方：`FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=29`、`SSD_HOST_LIMIT_MB=600`、`ONE_SESSION_INTERVAL=256`、`ONE_SESSION_FINAL_TOKENS=40000`、`traffic=6`、`concurrency=3`、`disk-gb=16`
- 基线：`BASELINE OK`（HEAD `432d6d35`、库 `fe2105529d9c57cf476d89bab6b644f6e95a9c35aeb9029ea256927ffda39d94`）
- 起止：`09:38:03` 起跑 → `09:42:22.996` 失败（`state.json` `finished_at`）
- `state.json`：`"state": "failed"` / `"stage": "lanes"` / `"exit_code": 1`（第 4/5/10 行）
- `one-session.log` 全文 4 行，末行：`[one-session] 主验收结束 rc=1 09:42:23`
- `failure_reason` 原文（共 3791 字符；48 个 sha256 键处显式省略，其余原样）：
  `RuntimeError: 服务已退出且后台未排空: {'enqueued': 48, 'committed': 48, 'lengths': [2048, 4096, 6144, 8192, …(48 项)…, 16384, 18432], 'keys': ['6996563f…','7af47e70…', …(48 个 sha256)…, 'de74c47f…'], 'write_skipped': [], 'write_failed': 0, 'write_skipped_benign': 0, 'skip_mode': '严格(strict, 默认)', 'capture_skipped': [], 'already_present': 0}`

## 2. 时间线（全部有来源）

| 时刻 | 事实 | 来源 |
|---|---|---|
| 09:38:03 | 起跑；写出 PRE-T2-PROBE 标记与横幅 | `one-session.log:1-3` |
| 09:40:03 | 服务就绪 `pid=30595` | `t1-i256-a1-main.log:2` |
| 09:40:17–09:41:13 | lane A 6 条（A01–A06），全部 `命中=0`、`skip=0` | `main.log:5-10` |
| 09:41:13–09:41:41 | lane C 3 条（C01–C03），`命中=0` | `main.log:12-14` |
| 09:41:51 | B01 `累积=7381 实际=7627 命中=0 4.5s skip=0` | `main.log:16` |
| 09:42:07 | B02 `累积=16353 实际=16375 命中=6144 9.9s skip=0` | `main.log:17` |
| 09:42:1x | **`INFO:     Shutting down`**（服务开始关停） | `server.log:668` |
| 09:42:17.941 | `v4-durable: key=c6bf8630… seq=1223 objects_bytes=191399984 accept_to_durable_ms=1630.72` | `server.log` |
| 09:42:19.711 | `v4-durable: key=de74c47f… seq=1249 objects_bytes=191767008 accept_to_durable_ms=2067.08` | `server.log` |
| — | `INFO:     Waiting for application shutdown.` → `INFO:     Application shutdown complete.` → `INFO:     Finished server process [30595]` | `server.log:696-698` |
| 09:42:22.996 | `state.json` 记 `failed` | `state.json` |

**最后一条水位（停机前，`server.log` 的 `ssd-watermark` 行）**：`queued=0 working=1 host_credits=121352192 host_limit=629145600 store_inflight=413139516 admitted=48 terminal=47 credit_acquires=48 credit_releases=47 durable_checkpoints=46 expected_checkpoints=48 degraded=0 lanes=4`
（更早一条为 `admitted=47 terminal=46 durable_checkpoints=46 expected_checkpoints=47`）

## 3. 已验证的机制（代码行号）

- 失败串来自 `测试/ssd_random_seg_acceptance.py:314`：`if server.poll() is not None: raise RuntimeError('服务已退出且后台未排空: %r' % totals)` —— 位于 `wait_drain()` 内；该函数在**日志签名连续 `quiet` 秒不变**时才算排空（`:305-312`），另有超时分支 `:315-316`。
- 驱动的停服调用点两处：`:562`（lane 全部结束后的"停服 + 独立审计"，会 `log('停服 exit=%s…')`）与 `:626-628`（`finally` 收尾）。**本次 `main.log` 中没有"停服 exit="行** ⇒ 未走到 `:562`。
- ⇒ 推断链只到这一步为止：**服务在驱动等排空期间已退出**，驱动据此抛错，随后 `finally` 的停服是补刀。**"谁先发的停机信号"属未验证，见 §5。**

## 4. 本次**未取得**的数据（逐项）

| 未取得 | 证据 |
|---|---|
| `hit-B-final.json` / `hit-A-1.json`（含 `hit_ok`） | **文件不存在**（全目录 `find` 无） |
| `summary.json`（含 verdict 各合同项） | **不存在** |
| `server-restart.log` / `audit.log` | **不存在** |
| `main.log` 的 `重启重放` / `审计 returncode=` / `判据:` / `SELFCHECK:` 行 | 均 **未读到**（grep 无匹配） |
| `one-session.log` 的 AB 阶段 rc / `compare rc=` / `停机触发点已到` | 均 **未读到** |
| `output-ab-H2.log` / `output-ab-M.log` / `output-ab-compare.log` | **不存在**（只有 `output-ab-H.log` 两行"启动"） |

**唯一可报的早期命中读数（来源 `hit-monitor-summary.json` 字段，非结论）**：
`requests_total=11`、`prompt_tokens_total=112641`、`cached_tokens_total=6144`、`overall_hit_ratio=0.0545`、`wall_seconds=137.2`；
`server_lines.CACHE-HIT=0`、`CACHE-MISS=12`、`MISS_by_reason={"no_checkpoint":1,"prefix_mismatch":9,"memory_prefix_available":2}`、`restored_events=0`。
（`prompt_tokens_total=112641` 与 `cached_tokens_total=6144` 均**远小于**门③ 所需的规模，且本跑在 B 段 16353/40000 即中断 ⇒ **不构成门③ 的任何读数**。）

## 5. 未验证项（**不得当结论**）

1. **谁向服务发出了停机信号** —— `server.log:668` 有 `INFO: Shutting down`（uvicorn 在收到 SIGTERM/SIGINT 时的正常输出），但**日志中没有任何发送者记录**；驱动自身的两处停服调用点（`:562` 正常路径、`:626-628 finally`）均与本次时序不符（`main.log` 无"停服 exit="行）。**未查**：进程树/父进程、harness 侧日志、机器上是否有其它脚本或会话在动 ftllm。**不得推断为"外部掐断"或"产品自停"。**
2. **解码长时间停滞的原因** —— `server.log` 中反复出现 `[Decode] alive = 0, pending = 1, context usages: 0.0%, Speed: 0.089743 / 0.134058 / 0.263577 / 0.180466 tokens / s`（`alive=0` 而 `pending=1`）。**未查**：这是否属已知的"重启重放停滞"同类现象、是否与 `interval=256` 下检查点数量增多（约 156 个）导致的后台压力相关。**不得作为主#8 的证据**（主#8 的证据另有其源）。
3. **48 enqueued/committed 与 46 durable 的差额（2 笔）** —— 停机前水位数如此，但其后 `server.log` 又出现两条 `v4-durable`（seq=1223/1249）。**未核**最终 durable 数是否补到 48（`summary.json` 缺失，无法判定）。
4. **本跑是否为"卡住"而非"被停"** —— 无证据支持任一说法。

## 6. 资源收尾

已按 `LIMITS.md`「拿到关键数字即 SIGTERM 停机 + 确认 GPU 显存归零」执行：wrapper 与 AB 阶段服务（pid 32988）均已停；`nvidia-smi` GPU 5–9 全部 **`0 MiB`**；无残留 `ftllm`。

## 7. 对主项的意义

- **主#10（门③ 重启命中）**：**仍未取得**（重启重放阶段未执行）。本跑比 a5 更差（a5 至少跑完主验收并拿到重启重放读数）。
- **主#11（门④ H/M 一致）**：**仍未取得**（AB 只有"启动"两行，随后被按规则停机）。
- **主#1（零丢点）**：本跑 lane A/B/C 已发出的请求中 `write_skipped` 为空、`skip=0`（`main.log:5-17`；`failure_reason` 的 `write_skipped: []`）——**与 a5 一致**，但本跑整体失败，**不单独作为新证据**。

---

## 8. 补充：停机原因（来源＝**用户口述**，非本仓库日志证据）

用户在事后告知：「**刚才其他项目误杀到你启动的**」。据此，§5.1「谁发的停机信号」有了外部原因：
**该 ftllm 服务（pid 30595）被其他项目的清理动作误杀**。日志侧证据仍只有 `server.log:668` 的
`INFO: Shutting down`（以及 `:696-697` 的正常关停两行），**发送者身份本仓库无记录**。

**影响评估（逐项，均基于已落盘证据）**

| 对象 | 是否受影响 | 依据 |
|---|---|---|
| 本跑（t1-i256-a1） | **受影响**：被迫中止（lane B 16353/40000）⇒ **门③/门④ 本次无读数** | `main.log:17`、`one-session.log:4`、`hit-*.json`/`summary.json` 不存在 |
| 数据完整性 | **未见脏数据**：`write_skipped=[]`、`write_failed=0`、各 lane `skip=0`、停机前 `degraded=0`；且关停为 graceful，关停前后仍写出两条 `v4-durable`（seq=1223/1249） | `failure_reason` 原文、`server.log` |
| 仓库与基线 | **未受影响**：工作区干净、`BASELINE OK`（HEAD `68e8db46`、库 `fe210552…`） | `git status`／manifest |
| 既有落盘数据 | **未受影响**（a5 阶段报告等均为静态文件） | 提交 `b06c91b6` 等仍在 |
| **唯一一次 256K 大考资格** | **未被消耗**（该跑未进行） | 256K 未启动 |
| 资源 | 已收尾：wrapper 与 AB 服务均停、**GPU5-9 全 0 MiB**、无残留 | `pgrep`／`nvidia-smi` |

**需要更正的旧表述**：本会话曾把 a2／a3 的中断**推断**为"会话/goal 重启清掉后台 job"。
现已知 i256-a1 属"**其他项目误杀**"，但 **a2／a3 是否亦为误杀仍未核实** ⇒ 该推断保持原状
（`SESSION-LEDGER-20261004.md` §4 已标「（推断）」），**不得**再被当作已证事实使用。
