# 门③ 根因定案：检查点粒度 = 2048（`--prefix_cache_checkpoint_interval` 无效）

- 日期：2026-10-04
- 数据来源运行：`t1-i256-a3`（PRE-T2-PROBE，interval=256、final-tokens=40000、disk-gb=16、traffic=6、concurrency=3）
- 运行性质：**PRE-T2-PROBE**（`t1-i256-a3-PRE-T2-PROBE.marker` 存在）⇒ 门③ 早期读数，**不替代 T2 正式验收**
- 本文所有事实均有「文件:行号 / 字段 / 命令输出」来源；**推断集中在 §5**，不得当结论引用

---

## 1. 本次运行结果（已验证）

| 项 | 值 | 来源 |
|---|---|---|
| 收口状态 | `state=failed` / `stage=done` / `exit_code=3` / `finished_at=2026-10-04T10:10:50.236` | `one-session-t1-i256-a3/t1-i256-a3/state.json` |
| failure_reason | `判据未全过: 合同③重启命中≥99%` | 同上 |
| 主验收 rc | `0`（`[one-session] 主验收结束 rc=0 10:10:50`） | `evidence/.../t1-i256-a3/one-session.log` 第 4 行 |
| 唯一 false 判据 | `合同③重启命中≥99%`（其余非 null 判据全 true） | `t1-i256-a3-main.log:27` |
| `all_pass` | `false` | `summary.json` / `main.log:28` |

判据原文（`main.log:27`）：

```
{"附加:prompt≤上限-256": true, "合同①零丢点": true, "合同①附:expected==durable": true,
 "合同②可持续(μ≤λ/1.2且p99≤10s)": true, "合同③重启命中≥99%": false,
 "合同④输出一致(H/M)": null, "合同⑤按链恢复字节一致": null, "合同⑥独立审计(四字段)": true,
 "合同⑦自检SELFCHECK": true, "合同⑧资源清零": true, "附:实时命中监控": true,
 "附加:发布后引用不可读=0": true, "附:drain 未超时(次数=0)": true,
 "附:lane B 达标≥目标 token": true, "附:配额淘汰=0": true,
 "not_covered_by_driver": ["合同④输出一致(H/M)", "合同⑤按链恢复字节一致"]}
```

关键附属数据：`合同①附` = `expected_checkpoints=58 / durable_checkpoints_lines=58 / store_snapshot_durable=56 / expected=58 / in_flight=2`；
`合同②` = `mu_median=1187.315 ms / p95=5139.732 / p99=6190.950 / max=6331.29 / λ=2888.523 / p99_limit=10000`；
`合同⑥` = `returncode=0 / missing_refs=0 / orphan_leaked=0 / catalog_journal_consistent=true / catalog_block_edges_checked=2512`（`route_b_roots=58`）。

## 2. 门③ 原始读数（已验证）

| 标签 | prompt_tokens | cached_tokens | ratio | 来源 |
|---|---|---|---|---|
| B-final | 40179 | 38912 | 0.968466 | `hit-B-final.json` / `main.log:24` |
| A-1 | 9034 | 8192 | 0.906797 | `hit-A-1.json` / `main.log:25` |

服务端自身证据（`server-restart.log`）：

```
127: [Prefix SSD] lookup: result=hit memory_tokens=0 candidates=19 prefix_mismatch=0 incompatible=0 deferred=0 failed=0 stateless=0.
130: [PrefixCache] restore: cached=38912 need_recompute=1267 all=40179 pos_ids=0.
144: [Prefix SSD] lookup: result=hit memory_tokens=0 candidates=4  prefix_mismatch=0 incompatible=0 deferred=0 failed=0 stateless=0.
147: [PrefixCache] restore: cached=8192 need_recompute=842 all=9034 pos_ids=0.
```

## 3. 决定性事实：粒度是 2048，不是 256（已验证）

1. 首跑 `server.log` 里 `[PrefixCache] enqueue:` 行 **恰好 58 条，且全部 `checkpoint=yes`**；
   其 `tokens=` 取值**无一例外是 2048 的倍数**：`2048 4096 … 34816 36864 38912`，**不存在 39936**。
   （命令：`grep -c 'enqueue:' server.log` → 58；`grep -c 'enqueue:.*checkpoint=yes'` → 58）
2. **独立算术校验**：把 14 条请求按 2048 整除求和
   - lane A：`floor(9034/2048)+floor(9767/2048)+floor(16379/2048)+floor(4624/2048)+floor(6385/2048)+floor(8669/2048)` = 4+4+7+2+3+4 = **24**
   - lane C：3+9+3 = **15**
   - lane B：3+4+2+6+4 = **19**
   - 合计 **58** ＝ `expected_checkpoints=58` **逐位吻合**（若 interval=256 生效应约 460，差 8 倍）
3. 两处独立通道互相印证：`candidates=19`（B-final）＝38912/2048；`candidates=4`（A-1）＝8192/2048；
   `cached` **精确等于** `floor(all/2048)*2048` ⇒ **对齐前缀被完整恢复，零额外缺口**。
4. 源码机制（`src/models/qwen3_5_persistent.inc`）：
   - `:1392` `const int length = snapshot->cachedLen, chunk = model->GetChunkedPrefillSize();`
   - `:1517` `bool checkpoint = length % CheckpointInterval() == 0 || ctx->inputTokens - length < chunk || length == ctx->intParams["ssd_branch_boundary"] || length == ctx->intParams["ssd_force_checkpoint"];`
     ⇒ 检查点**只在"快照捕获点"被判定**，捕获点按 chunked prefill 分块前进 ⇒ `interval` 只能在捕获点上"再筛"，**无法加密**。
   - `:73-80` `CheckpointInterval()`：读 env `FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL`，未设时**源码默认 1024**
   - `tools/fastllm_pytools/util.py:907-909` CLI（`default=-1`，帮助串写"默认 2048"）→ `util.py:557` 映射到 env
   - `chunk` 默认＝`defaultChunkedPrefillSize`：`src/models/qwen3_5.cpp:9098` 赋 **2048**；`src/models/basellm.cpp:3606-3611` `GetChunkedPrefillSize()`
   ⇒ **只要 interval ≤ chunk，就把 interval 调小也不产生任何新检查点（等于无效参数）**

> 未取得：`CheckpointInterval()` 运行时真实返回值（无日志打印），因此**无法区分**"env 未生效（回落到 1024）"与"env 生效但被 2048 捕获点吞掉"。二者对本结论**等价**：观测到的粒度都是 2048。

## 4. 门③ 判据：两条重放都判 ⇒ 结构性不可达（已验证）

- 合同原文：`evidence/machine-accept-20261001/ONE-RUN-CONTRACT.md:10` —— "重启后重放**最长请求**：`cached=<N> all=<M>`，要求 `N/M ≥ 0.99`"。
- 驱动实现：`测试/ssd_random_seg_acceptance.py:576` 重放 **两条**（`B-final` = lane B 末轮最长；`A-1` = lane A 第一条）；
  `:732` `'pass': all(v['hit_ok'] for v in hits.values())`；`:589` `hit_ok = (cached > 0) and (hit_ratio >= 0.99)`。
- **A-1 的长度与 T2 规模无关**：`draw_len`（`:379-386`）是固定分布（60% 3K–12K／25% 12K–32K／15% 32K–65K），**不使用 `--final-tokens`**。
- 在 2048 粒度下 `A-1` 的命中上限 = `floor(N/2048)*2048/N`，要 ≥99% 需 **N ≥ 204700**，而 `draw_len` 上限 65536
  ⇒ **门③ 在 T1 与 T2 都几乎必然失败**（T2 的 B-final 256026 → 253952/256026 = 99.19% 可过，A-1 过不了）。
- 该"两条都判"结构**不是批0 引入的**：批0 前副本 `fastllm-ssd-rewrite/.scratch-prebatch0-20261003/ssd_random_seg_acceptance.py:565`（同两条重放）与 `:659`（同 `all(...)`）已存在；批0 只把阈值 `cached>0` 改为 ≥0.99（`EXPERIENCE.md:438`）。
- 合同 `:88` 按"interval=256 ⇒ 约 1000 检查点"做门⑦成本预算，与实测 58 差 17 倍 ⇒ **合同前提（256 生效）与产品实际不符**。

## 5. 推断（未实测，不得当结论）

- **（推断）** 追加 `--chunked_prefill_size 128/256` 可能让捕获点变细到页/256 粒度，从而：
  A-1 上限 = 8960/9034 = 99.18% ≥ 99%；B 上限 = 39936/40179 = 99.40% ≥ 99% ⇒ 门③ 可按 99% 真达标。
  未验证点：①该参数是否真的改变快照捕获点；②对预填速度的影响；③检查点数 ×8~16 后的门⑦自检耗时与磁盘元数据增长；
  ④页边界硬校验（`inc:2668` `length % pool->pageLen == 0`，`pageLen=128`）与 256 的关系（256 是 128 的整数倍，算术上相容）。
- **（推断）** 存储增量不会同倍增长：本轮 58 检查点 `live_bytes=10,575,282,827`（≈10.5 GB）与"去重后约 12.9 万 token × 92,207 B/token ≈ 11.9 GB"同量级
  ⇒ 对象在检查点间是共享的；加密粒度主要增加**元数据与提交次数**，而非成倍增加 KV 字节。**未实测**。

## 6. 待拍板（不自行决定）

见会话正文的四方案（A 真修粒度／B 判据回合同原文／C 改判为"对齐零缺口"／D 按粒度换算阈值）与推荐。

## 7. 相关记录

- `EXPERIENCE.md` 本轮新增 4 条（门③根因、EXP:433 规律被推翻=巧合、释放过早致门④门⑤无数据、`pgrep -f` 自匹配第三次）
- 同轮失败项：门④（主#11）与门⑤（主#12）**仍无数据**（AB-H 阶段在模型加载中被停止，见 EXPERIENCE 本轮条目）
