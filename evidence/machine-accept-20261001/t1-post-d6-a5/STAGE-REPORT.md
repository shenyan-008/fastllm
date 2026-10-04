# T1 #5 阶段报告（tag `t1-post-d6-a5`）—— 主链第一次"完整跑通的小考"

- 日期：2026-10-04
- 用途：**只用于验证"功能本体"**。产物**不得用于判门③**（压缩额度口径；驱动 `测试/ssd_random_seg_acceptance.py:733` 明写"仅 --interval 256 下判合同门③"）。
- 配方（取自 `EXPERIENCE.md:393`，避开两条已知假象：pin 压到 2 MiB⇒假复现、host 压到 256⇒`host_budget_no_victim` 假洞）：
  `FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=29`／`SSD_HOST_LIMIT_MB=600`／
  `ONE_SESSION_INTERVAL=2048`／`ONE_SESSION_FINAL_TOKENS=40000`／
  `ONE_SESSION_TRAFFIC=6`／`ONE_SESSION_CONCURRENCY=3`／`ONE_SESSION_DISK_GB=16`
- 环境绑定：库 `8547964eafd932ec6433367d256f355b265c8039169c84c3ec3ff1c346afa3c5`；git HEAD `d3c16caf371469dd812c70ee1fb12f17120fdc6b`；开跑前 `--check` = `BASELINE OK`。
- 起止：08:27:32 起跑 → 主验收 08:35:42 收口（`all_pass=False`）→ 08:40 按"拿到关键数字即停机"规则 SIGTERM 停止（AB 阶段只起了个头）。
- 原始日志：本目录 `t1-post-d6-a5-main.log`（28 行）、`one-session.log`、`output-ab-H.log`、`t1-post-d6-a5-NOT-FOR-GATE3.marker`；run 侧 `state.json`／`hit-*.json` 位于 `build-rewrite/ssd-throughput-v4/one-session-t1-post-d6-a5/t1-post-d6-a5/`（`build-rewrite/` 被 gitignore，故本报告逐字转录关键行）。

## 1. 判据（`main.log:27` 逐字引用）

```json
{"附加:prompt≤上限-256": true, "合同①零丢点": true, "合同①附:expected==durable": true,
 "合同②可持续(μ≤λ/1.2且p99≤10s)": true, "合同③重启命中≥99%": false,
 "合同④输出一致(H/M)": null, "合同⑤按链恢复字节一致": null,
 "合同⑥独立审计(四字段)": true, "合同⑦自检SELFCHECK": true, "合同⑧资源清零": true,
 "附:实时命中监控": true, "附加:发布后引用不可读=0": true, "附:drain 未超时(次数=0)": true,
 "附:lane B 达标≥目标 token": true, "附:配额淘汰=0": true,
 "not_covered_by_driver": ["合同④输出一致(H/M)", "合同⑤按链恢复字节一致"]}
```

`main.log:28`：`COMPLETE ... all_pass=False`；`main.log:26`：`跳过/脏状态口径: 严格(strict, 默认)：write_skipped/capture_skipped/degraded 全 0`。

## 2. 奔跑证据（逐字引用关键行）

| 行 | 原文 |
|---|---|
| 2 | `[08:29:17] 服务就绪 pid=6821` |
| 5–10 | `A01…A06`：`命中=0`、每行 `skip=0`（lane A 首次写入，命中 0 属预期） |
| 12–14 | `C01…C03`：`命中=0`（并发混合） |
| 16–20 | `B01 累积=7381 实际=7627 命中=0 skip=0` → `B02 命中=6144` → `B03 命中=14336` → `B04 命中=18432` → `B05 累积=40000 实际=40179 命中=30720 skip=0` |
| 21 | `[08:32:38] 停服 exit=-15，开始独立审计` |
| 22 | `[08:33:28] 审计 returncode=0` |
| 23 | `[08:35:11] 服务就绪 pid=9222`（**重启阶段跑通**） |
| 24 | `[08:35:34] 重启重放 B-final: prompt=40179 cached=38912 21.3s` |
| 25 | `[08:35:40] 重启重放 A-1: prompt=9034 cached=8192 5.5s` |

`audit.log` 第 2 行：`[v4-audit] 1/1 个目录通过`。

## 3. 合同③"false"的定性：**interval 粒度算术，不是缓存没命中**

门③ 的分子算法为 `cached = floor(all / interval) × interval`。实测值与算术值**逐位相等**：

| 样本 | `all` | interval=2048 算术 | 实测 cached | 一致 | ratio |
|---|---|---|---|---|---|
| B-final | 40179 | `floor(40179/2048)×2048 = 38912` | **38912** | ✅ | 0.968466 |
| A-1 | 9034 | `floor(9034/2048)×2048 = 8192` | **8192** | ✅ | 0.906797 |

⇒ **凡对齐到一个 interval 的检查点全部命中、一个不漏**；尾差（1267／842 token）从不入箱，故 0.99 在 interval=2048 下**结构性不可达**。
同一份数据换成 interval=256（T2 口径）：`39936/40179 = 0.993952`、`8960/9034 = 0.991809`，**均 ≥0.99**；T2 目标 `256000/256026 = 0.999898`。

## 4. 对主表的映射（本阶段能下的结论）

| 主项 | 本阶段结论 | 依据 |
|---|---|---|
| 主#1 零丢点（门①） | ✅ **T1 层通过** | 合同①=true；全 lane `skip=0`；严格档 `write_skipped/capture_skipped/degraded` 全 0 |
| 主#14 `expected==durable`（门①） | ✅ **T1 层通过** | 合同①附=true |
| 主#13 门⑦自检（门⑦） | ✅ **T1 层通过**（interval=256 的耗时仍待 T2） | 合同⑦=true |
| 主#10 重启命中（门③） | **T1 层为正面证据**（对齐部分 100% 命中）；**正式结论待 T2** | 见 §3 |
| 主#2 毒检查点／整段重导 | **未触发**（不能算过） | `parent-adopt failed` 未出现；但 `附加:发布后引用不可读=0` 为 true |
| 主#4／#5／#6／#7／#8／#9 | **未触发或无单项证据**（不能算过） | 日志未出现对应路径；取消路径未触发 |
| 主#11 输出 H/M 一致（门④） | **本阶段未取** | AB 阶段仅起了个头（只有 `output-ab-H.log`）即按规则停机；合同④=null |
| 主#12 链式恢复字节一致（门⑤） | **本阶段未取** | 合同⑤=null（原设计由 T2 后 `routeb_probe` 补跑） |
| 主#15 256K 整链路 | **未做** | 唯一一次大跑，尚未进行 |

另：合同②可持续、合同⑥独立审计、合同⑧资源清零、`附:配额淘汰=0`、`附:drain 未超时(次数=0)`、`附:lane B 达标≥目标 token`、`附加:prompt≤上限-256`、`附:实时命中监控` 均为 **true**。

## 5. 停机与资源清零

- 停机依据：`LIMITS.md`（2026-10-02 用户批准）——"每次仍执行『拿到关键数字即 SIGTERM 停机 + 确认 GPU 显存归零』"。
- 方式：**两次 SIGTERM**（wrapper 6716；server 10847 → 重生 13441 后补一次），**未使用 SIGKILL**。
- 结果：wrapper／ftllm 均无残留；`nvidia-smi` GPU5–9 **全部 0 MiB**。

## 6. 已知存疑（未核实，不得当作结论）

- 监控子代理报告"main.log 中未读到 `v4-durable` 关键词"；但该行在 a3 的 main.log 中存在过。**此点未核实**。
- `合同③` 的 `hit_ok` 判定阈值当前仍为 **0.99**；用户已于 2026-10-04 表示"命中率允许宽限到 95%"，**尚未在代码/合同中落地**（见 `LIMITS.md` 末条）。

## 7. 本报告的效力边界

- 本跑为**压缩额度口径**，**不得用于判门③**；所有门级结论必须以 T2（interval=256、256000 token）为准。
- 本报告只陈述日志原文与可复算的算术，不含推测；凡"未触发"者一律记为**未验证**，不记为通过。
