# t1-i256-a4 数据来源清单（R5：每条都带来源；sha256 可逐字节复核）

- 生成时间：2026-10-04 11:05:33
- 运行：tag=t1-i256-a4（PRE-T2-PROBE：interval=256 / final-tokens=40000 / disk-gb=16 / traffic=6 / concurrency=3）
- 库指纹：
- git HEAD（开跑时）：39f5e862b796644eb10565a9fc7db18787ce5b42

| 落盘文件 | 来源（原始路径） | sha256(前16) | 说明 |
|---|---|---|---|
| `hit-B-final.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/hit-B-final.json` | 24ccf396669a2834 | 门③ B-final 原始读数 |
| `hit-A-1.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/hit-A-1.json` | 4801cc49fa670fec | 门③ A-1 原始读数 |
| `summary.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/summary.json` | 67c089347e595a5f | 阶段1 全量判据 |
| `hit-monitor-summary.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/hit-monitor-summary.json` | a29c0311be40852d | 在跑命中/服务端计数 |
| `routeb-probe.log` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/routeb-probe.log` | fd89bbf9e6e7c632 | 门⑤ 探针原始输出 |
| `audit.log` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/audit.log` | e9ef791b443a4f6c | 门⑥ 独立审计原始输出 |
| `manifest.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/manifest.json` | 28e35c5977673668 | 口径与 env 证据 |
| `preflight.json` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/preflight.json` | 843fcdc67f09fee4 | 预检证据 |
| `loaded-library.txt` | `build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/loaded-library.txt` | 50f98f3e7bcc1ce0 | 实际加载的库指纹 |
| `compare.txt` | `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/compare.txt` | 2fc7c892966dd578 | 门④ compare 原始文本 |
| `compare.json` | `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/compare.json` | 2ae95989a72f7372 | 门④ compare 原始 JSON |
| `H-summary.json` | `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/H-summary.json` | 8fa662c6deb99128 | 门④ H 阶段摘要 |
| `H2-summary.json` | `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/H2-summary.json` | 8a5849cd618fb5bb | 门④ H2 自一致基线摘要 |
| `M-summary.json` | `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/M-summary.json` | 894ea4ad2e9a9cdb | 门④ M 阶段摘要 |
| `server.log` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/server.log` | 989054bddb1bf55b | 阶段0 探针服务端完整日志（粒度原始证据） |
| `hit-B-final.json` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/hit-B-final.json` | 01b43accdc4f29c7 | 探针 门③ B-final |
| `hit-A-1.json` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/hit-A-1.json` | 6788b035bcb167dd | 探针 门③ A-1 |
| `summary.json` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/summary.json` | 7b8156eceafddddb | 探针全量判据 |
| `state.json` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/state.json` | b0879a53b6f85cd9 | 探针终态 |
| `manifest.json` | `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/manifest.json` | dcd0bc8ab26df33a | 探针口径与 env（含 chunked_prefill=256） |

## 派生（抽提）文件（内容 = 对原始日志的机械过滤，未做任何加工）

| 文件 | 抽提命令 |
|---|---|
| `ab-data/WRITE-SKIPPED-LINES.txt` | `grep -h "write_skipped" $AB/*/server.log $AB/*/*/server.log` |
| `grain-probe-data/LOOKUP-RESTORE-LINES.txt` | `grep -h "candidates=\|restore: cached=\|CACHE-HIT\|CACHE-MISS" $GP/server.log` |
| `grain-probe-data/ENQUEUE-TOKENS.txt` | `grep -o 'enqueue: tokens=[0-9]*' $GP/server.log \| awk -F= '{print $2}'` |

## 未纳入版本控制但同轮存在的（如实声明）

- `build-rewrite/ssd-throughput-v4/output-ab-t1-i256-a4/hitvsmiss/{H,H2,M}/**/server.log` 全量（合计约 331 KB）：本轮**未**整份复制（体积），已用 `WRITE-SKIPPED-LINES.txt` 抽提关键行；如需全量可另行复制。
- `build-rewrite/ssd-throughput-v4/grain-probe-t1-i256-a4/t1-i256-a4-grain/cache/`、`build-rewrite/ssd-throughput-v4/one-session-t1-i256-a4/t1-i256-a4/cache/`（落盘缓存本体）：属运行产物，未复制。

## 补录（2026-10-04）：`.log` 的副本说明

仓库 `.gitignore:1` 为 `*.log`（全局忽略）⇒ 原始 `.log` 无法入库。按本仓既有写法（证据以 `.txt` 承载），
已把本轮**全部** `.log` 逐字节复制为同名 `.log.txt` 并入库：

- `run-data/routeb-probe.log.txt`（门⑤ 原始输出）、`run-data/audit.log.txt`（门⑥ 原始输出）
- `grain-probe-data/server.log.txt`（阶段0 探针服务端完整日志＝粒度原始证据）
- `ab-data/H-warm-server.log.txt`、`ab-data/H-hit-server.log.txt`（门④ H 阶段服务端日志，`ssd_pin_window_budget` 的上下文来源）
- 包装器五段日志：`one-session.log.txt`、`nohup.log.txt`、`t1-i256-a4-main.log.txt`、
  `t1-i256-a4-grain-probe.log.txt`、`output-ab-{H,H2,M,compare}.log.txt`

未复制为 `.txt` 的（如实声明）：`H2/hit/server.log`、`M/server.log`（其 `write_skipped=0`，摘要已入库）。

## 补录 2（2026-10-04，用户批准"方案 A"）：补齐 + 布局修正，使证据可被工具直接消费

**问题（实测）**：把 `extract_verdict.py` 指向"只有版本库内容"的目录时，②③④ 全部报"未取得"
—— 证据虽已入库，但（a）工具只认 `.log`、我入库的是 `.log.txt`；（b）**主跑的 `server.log`
与 `server-restart.log` 我根本没复制**（门①②⑦③ 全靠它们）；（c）探针数据放在主跑目录的子目录里，
导致按 mtime 取数会挑到探针那轮。

**修正**：
1. 复制主跑 `server.log`（299,868 B）→ `run-data/server.log.txt`；
   `server-restart.log`（56,740 B）→ `run-data/server-restart.log.txt`。
2. `extract_verdict.py`：取数改为同时接受 `.log` 与 `.log.txt`、并递归子目录（`newest_any`）；
   门③ 的 `summary.json` 优先取本轮 run-dir，取不到才回退 logdir。
3. 布局按仓库既有约定改为**一轮一个证据目录**：原 `t1-i256-a4/grain-probe-data/`
   `git mv` → `t1-i256-a4-grain/`（只改位置，内容逐字节不变）。
4. `EXTRACT-VERDICT-FROM-EVIDENCE.txt`：只指向证据目录跑出的八门表（证明证据自足）。

**复验**：见同目录 `EXTRACT-VERDICT-FROM-EVIDENCE.txt`；门③ 读到主跑的 `38912/40179`（不再误读探针的 6144/8101）。
