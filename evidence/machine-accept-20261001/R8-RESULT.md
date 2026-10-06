# r8 真机验收结果（2026-10-02，S1 批）——**重启命中首次通过**

库：`f136822efd0c36e2…`（含 S1-1..S1-5 + INV-1）；参数：间隔 **256**、`GPU_PIN=2048 MiB`、`D2_STAGING=256 MiB`。
运行：`02:21–02:44`，`random-seg-20261002d/random-seg-r8/`；日志 `evidence/machine-accept-20261001/random-seg-run8.log`。

## 判据
| 判据 | 结果 | 实测 |
|---|---|---|
| ① 不超上下文上限 | ✅ | 最大 prompt **256026** ≤ 262144−256 |
| ② 零跳过 | ❌ | 仍有跳过，但性质已变：**超限状态对象变成"发布前显式拒绝"**（`v4_state_exceeds_decode_limit` 3 次） |
| ③ 落盘节拍 | ✅ | — |
| ④ 独立审计 | ✅ **首次通过** | `[v4-audit] 1/1 个目录通过`（`returncode=0`） |
| ⑤ **重启命中** | ✅ **首次通过** | **B-final: prompt=256026 → `cached=47104`（302.8s）**；A-1: 9034 → `cached=8192` |
| all_pass | false | 仅因 ② |

## 关键判读
1. **"长上下文完全取不回" 已被打破**：重启后能从 SSD 恢复 **47,104 token**，恰好落在审计预测的
   "state 对象 8 MiB 上限 ⇒ 约 47.2K token" 门槛上（超过该长度的检查点现在被**显式拒绝**而不是静默发布）。
2. **审计首次干净**：S1-2 的写入侧对称校验让"发布成功但读不回"的检查点不再进入清单 ⇒ 目录一致。
3. **S1-5 不足**：`ssd_d2_submit` 仍 6 次（r7 为 8 次）⇒ D2 暂存从 64 MiB 提到 256 MiB 只减轻未根治，
   真正修法是改提交循环/背压（列为 S1-3b）。

## r9 验收判据（S2 之后跑，必须先修红再跑）
1. ② **零跳过**：不再出现 `v4_state_exceeds_decode_limit` / `v4_manifest_exceeds_decode_limit` /
   `v4_object_exceeds_decode_limit`（S2-1 让 state 变成 O(1)、S2-2 让清单变树）；
   `ssd_d2_submit` 归零（S1-3b）。
2. ⑤ **重启命中应接近全长**：`cached_tokens ≥ 250000`（而不是 47,104）。
3. ④ 独立审计通过；`missing_refs=0`、`orphan_leaked=0`、`catalog_journal_consistent=true`。
4. 开 `FASTLLM_PREFIX_CACHE_SELFCHECK=1`，断言 **"已发布 == 可恢复"**（S1-2 的对称性在长上下文下也成立）。
5. 记录 **256 vs 512** 的写盘代价（检查点数、`accept_to_durable_ms`、端到端吞吐/延迟 μ≤λ/1.2），据以定 VER-3。
