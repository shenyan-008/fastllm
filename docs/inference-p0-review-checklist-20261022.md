# 方案审查清单（2026-10-22，审查复算纠错版）

> 实施交接补充：审查已完成，原七块报告/原文冻结与最终37+6工具测试收据在`logs/p0-review-corrections-20261022T013228Z/`；R1/T0所有权模型未实现/未跑。新实施入口为[完整提示词](inference-p0-implementation-next-window-20261022.md)。本清单审查纪律与七块DoD继续有效，不授权服务/GPU动作。
> 本文件是**审查清单本体**，由 `inference-p0-review-prompt-20261022.md` 引导过来。照 §0–§10 逐项执行。

> 旧09:20版与被审原方案已冻结于 `logs/p0-review-corrections-20261022T013228Z/original-documents/`；审查报告引用该冻结版行号。本版修正清单自身的算术与错误前提，仍要求七块输出和逐项证据。

> 目标：逐条判定证据是否支持结论、方案是否可执行且不引入新缺陷。只读：不改文件、不构建、不启停、不发请求、不跑 GPU（除非用户批准）。

---

## 0. 审查者纪律

1. 每条判断必须带证据：`文件:行号` 或 `SQL` 或 `日志路径 + 字段名`。没有证据的判断写"无法判断"。
2. 不许用"整体不错/建议继续"这类空话；不许复述原文凑字数。
3. 区分三件事：**证据不足**（数据不能支持）、**推理错误**（数据支持但结论推错）、**方案缺陷**（结论对但修法有问题）。
4. 允许质疑文档本身（包括作者写错的数字、错的措辞、错的因果）。
5. 一次审查只读，不"顺手修"；发现问题写修改建议，不落地。

---

## 1. 审查对象清单（逐项确认存在且可读）

| 类别 | 对象 | 关键位置 |
|---|---|---|
| 交接 | `fastllm/docs/inference-p0-handoff-20261022.md` | §0 文档地图、§2 现场、§3 证据、§6 部署、§9 复现 |
| 方案 | `fastllm/docs/inference-p0-fix-plan-20261022.md` | §1 基线、§3 F1–F6、§4 阶段、§5 正确性、§9 伪代码、§10 决策 |
| 源码 | `src/models/qwen3_5.cpp` | 5296–5375 快照拷贝；10798–11100 `TryRecordPagedPrefixCacheExtra`；36922 `appendDFlashChunk`；37000–37160 chunk profile/Draft 段；5057 开关；5086/5090 上限 |
| 源码 | `src/models/basellm.cpp` | 760–800 publish worker；830–1012 `TryRecordPagedCache`；1034 默认 extra |
| 源码 | `include/utils/checkpoint_trace.h` | 限流与 `FASTLLM_PROFILE_RECORD` |
| 数据 | `logs/p0-nsys-16k-20261022-c/nsys-16k.sqlite` | kernel / runtime / memcpy / session start |
| 数据 | `logs/p0-100k-20261022-b/server.out` | 50 块 profile、事件时间线 |
| 数据 | `logs/p0-cancel-20261022-b/repro.log` | 90.75 s 假案复现 |
| 脚本 | `logs/p0-100k-20261022-b/probe_v2.py`、`run.sh`、`logs/p0-nsys-16k-20261022-c/run_nsys.sh` | 可执行性 |
| 入口 | `AGENTS.md`、`AGENT_HANDOFF.md`、`EXPERIENCE.md` | 横幅与教训是否自洽 |

---

## 2. 审查层次（L0–L5，逐层给结论，不许跳层）

- **L0 事实层**：文档写的现场（分支/HEAD/master/工作区条目/端口/显存/包 SHA）与当前机器是否一致？命令能否直接跑通？
- **L1 证据层**：每条结论是否有原始数据？能否用给定 SQL/脚本复算出同样的数字？
- **L2 归因层**：结论是否**唯一**解释？列出至少 2 个替代解释，并说明用什么只读证据排除。
- **L3 方案层**：每个修复项的必要性、充分性、正确性、时序、内存、并发、可测性、回退。
- **L4 执行层**：阶段划分、判据可测性、构建规范、部署命令、留痕、失败处理。
- **L5 文档层**：零上下文 AI 能否只靠文档在 30 分钟内跑起来？找出所有断链、过期描述、自相矛盾处。

---

## 3. 数字复算清单（每个都要写算式 + 结论"一致/不一致/无法复算"）

1. GPU5 idle：分别复算旧主张 `1.246/10.114=12.32%` 与完整窗口 `1.336436729/10.114278561=13.2133668%`；检查旧值是否漏首尾90.448359ms。
2. 边界舍入合计992.7ms，精确合计992.643900ms；内部其余253.344470ms，以及窗首15.658174/窗尾74.790185ms必须互斥归位。
3. 线性状态近似 `48×3.14=150.72MiB` 与TP分片量；另核对实际 `80×524032B=39.98046875MiB` 的device/层/head归属，禁止把不同设备/状态混作吻合证据。
4. 旧算式40.5MiB/36.5ms=1.163GB/s的分子分母是否同一批拷贝；PCIe3 x16理论约15.75GB/s，6GB/s不得称理论。API等待与DMA时间分别核验，不能据错误口径判链路慢。
5. malloc/free=264.199837ms与381.068006ms边界，剩116.868169ms按同线程API裁窗/非API互斥分解；不能整段混入跨窗同步。
6. 尾部单块 `86+24+4=114ms`、`1874+114=1988ms` 与全50块均值分别复算；host-call比例不能与另一窗口NVML94.3%互证。
7. 整数列表 `92,82,61,89,98,89,89,92,92,92` 均值=87.6%；另复算未舍入值、chunk-begin锚点逐秒和尾段分母，不能与不同窗口整窗占比混算。
8. 8×151MiB=1208MiB≈1.267GB，38×8=304MiB/卡；另计草稿约39.98MiB/份、pinned/shadow/SSD在途强引用与并发，容器8条不是进程硬上限。显存余量按同单位当轮实测。
9. 2048×5120×2B=20MiB，5对逻辑记录200MiB；200MiB/6GB/s=34.95ms。先关联既有peer API与CUPTI记录，不能从逻辑D2H/H2D条目直接证明物理host bounce/耗时。
10. 101508/2048=49.56445→50块（49×2048+1156）；核对50个事件跨并发断行恢复，45只是同一行完整数，不预设丢失5条。
11. 原交接仅列3条示例；SQLite是否覆盖全部7边界，以及0.019–0.040ms何时舍入为0.0ms，必须明确API start/end定义。
12. 第一与第四target差 `1198.998437−1109.353813=89.644624ms`，不能未经控制就归因冷启动或不可消除。

---

## 4. 结论审查（C1–C12，逐条判定：支持 / 部分支持 / 不支持 / 无法判断）

| 编号 | 结论 | 要判定的点 |
|---|---|---|
| C1 | GPU5–8 是预填卡，GPU9 是草稿卡 | kernel 名字/gridY/计数是否足以排除"GPU5 在解码或跑草稿" |
| C2 | 预填窗口 GPU5 完整窗 idle（旧主张12.3%） | 窗口定义（第 1 块 begin → 最后一块 checkpoint_end）是否会把"块间/块首"漏算或多算 |
| C3 | 空档是 host 迟到 | `launch_to_kernel=0` 是否足以排除"kernel 已提交但被 stream 依赖阻塞" |
| C4 | 边界组成的API/DMA/草稿分摊是否互斥 | 是否漏掉 NCCL Broadcast 本身的执行时间；`cudaMemcpyPeer/2D` 计入哪一项 |
| C5 | malloc 抖动 264 ms | 是否与 C4 的"89 memcpy"重复计算 |
| C6 | 快照 151 MiB 必要 | 是否可用 paged KV 重建线性注意力状态（读码确认，不要只信注释） |
| C7 | 草稿中间块只物化不猜词 | `generateDrafts = isLastChunk && ...` 之外，`appendDFlashChunk` 内部是否仍会做推测 |
| C8 | 100K 可完整跑完 | probe json 是否可能被截断（`done=true` 与 `[DONE]` 是否对应） |
| C9 | 90.75 s 是探针自杀 | T0 复现是否等价（同探针、同心跳间隔、同端口写死行为） |
| C10 | 同窗口NVML偏差方向是否有原始证据 | 同窗口 NVML 91–100% 与 kernel 61–98% 的差异，是否能用采样窗口解释 |
| C11 | 五个20MiB feature迁移及真实peer/fallback路径 | 5 是"层组"还是"设备"，D2H/H2D 的源目设备是否确认 |
| C12 | NCCL、首块差异、target内空档是否已证明不可消除 | 这 135 ms 是否真的与 host 无关（有无 kernel 级证据） |

每条必须写：**支持它的证据 → 可能的替代解释 → 用什么只读方法排除**。

---

## 5. 方案审查（F1–F6，每项 10 问）

对每个 F，逐条回答（不适用写"不适用"并说明）：

1. **必要性**：不做会怎样？它是否只是把空档搬到另一个阶段？
2. **充分性**：单独做它，能解释多少 ms？与文档给的收益数字是否对得上？
3. **正确性**：数据完整性（读到的是不是块尾完整状态）、生命周期（谁持有、谁释放）、错误路径（异常/abort 时是否泄漏或写坏）。
4. **并发**：多请求（`max_batch 8`）、TP 4 卡、后台 worker 同时访问时是否安全。
5. **时序**：join 点是否明确？有没有"上一份未完成就复用"的窗口？
6. **内存**：显存/主机峰值增量、碎片、池化上限、与 `gpu_mem_ratio 0.96` 的余量。
7. **可测性**：怎么证明它生效（哪个指标、哪条 SQL）？失败时怎么发现（不是"看总时间"）。
8. **回退**：能否单点回退（env 或换包），回退后是否残留状态。
9. **兼容**：restore 路径、L2/SSD 落盘、flush/页回收、abort、warmup。
10. **代码定位**：文档给的 `文件:行号` 是否准确（逐个打开确认，写"准确/偏移 ±N 行/不存在"）。

### 额外专项问题

- **F1a 竞技场**：切片指针给 `Data.cpuData` 后，`FreeSpace`/`ClearTensorParallelLayout`/`CopyFrom` 会不会写竞技场？竞技场容量只增不减，会不会随上下文增长到不可控？`MultiCudaRunDeviceCallbacks` 的 join 语义改单流后是否仍覆盖所有设备？
- **F1b 双槽**：D2D 时刻是否严格在 target 之后、下一块写入之前？`restore`（冷启动恢复）时槽的初始化路径是否覆盖？槽复用前 join 放在"下一块边界"会不会与 `TryRecordPagedCache` 的早退分支（`return false`）冲突导致永不 join？
- **F2 池化**：分配点未定位就先改池化，是否可能改错对象？改动后如何证明"没有泄漏/没有峰值上涨"？
- **F3 P2P**：现有wrapper已查询peer并调用cudaMemcpyPeer（CUDA:6513–6566），驱动只读P2P读写OK，但实际CUDA方向结果/物理路径仍须记录；若不可用，方案是否退化成"仍然 200 MiB bounce"？只传"投影后小张量"是否改变了草稿语义？
- **F4 草稿旁路**：`releaseDFlashHidden`、`eraseLongPrefillDraftCache`、`commitEndsRequest` 的时序是否依赖"同步完成"？第一次 decode 前的 join 由谁保证？
- **F5 频率**：调 `INTERVAL_PAGES` 会不会像历史那样连带压缩预填块（注释 5072 的 3.6 倍亏损）？如何用一条只读检查证明块仍是 2048？
- **F6 探针**：`probe_v2.py` 的 deadline 语义是否会在长请求上误判？心跳计数是否被算进"数据事件"？

---

## 6. 遗漏面清单（逐项标：已覆盖 / 未覆盖 / 不适用 + 理由）

1. target 段内零散空档（复算 >1ms 为24次/139.659060ms，最大54.445463ms；旧22次/135ms须给筛选条件）——方案是否处理？
2. 冷启动第一块 +90 ms。
3. NCCL AllReduce→Broadcast 的同步成本（旧20–26ms/块归因须复核；Broadcast已在kernel busy内）。
4. 视觉编码（0–28%，约 6 s）是否被算进"预填判据"？用户口径是预填还是含视觉？
5. 解码阶段是否被这次改动影响（快照/草稿都在 decode 也用）。
6. 每边界 5 次 20 MiB 往返的 P2P/带宽上限。
7. `cudaMalloc/cudaFree` 抖动的**触发条件**（为什么只在某个边界出现）。
8. Python 侧：`asyncio.to_thread`、GIL、API 层是否也在关键路径。
9. NVML 采样口径（若最终验收只能用 NVML，判据要不要打折）。
10. nsys 自身开销（带 nsys 启动 395 s vs 135 s）是否污染被测行为。
11. 多请求并发（`max_batch 8`）下空档是否叠加。
12. abort / restore / L2 恢复 / flush 四条非稳态路径。
13. 100K 只跑一次的策略：若首次验收失败，回退与再验的规则是否写清。
14. T10 的 P2P 能力、PCIe 拓扑（是否同 switch）。
15. SM75 + FP8 模拟是否影响"target 内部是否也可能有空洞"的判断。
16. 主机内存带宽（40 MiB memcpy × 4 卡并行是否打满）。
17. SSD drain 与关服务时长是否会被误判为"卡死"。
18. 构建规范（新目录/30 线程/SM75/单构建）是否被方案违反。
19. 留痕规范（`actions.jsonl` 先写后做）是否在方案里被要求。
20. 回退是否可在 5 分钟内完成。

---

## 7. 流程与文档审查

- **用户基线**：分块 2048、不启停生产、只用 SIGTERM、三重确认、禁宽匹配——方案/提示词是否全部体现。
- **判据可测性**：`idle ≤8%`、`memcpy ≤10 ms`、`gap ≤100 ms`、`逐秒 ≥95%` 是否每条都有明确测量方法与失败判定。
- **部署命令可执行性**：把交接 §6 的三段命令逐行核对（路径存在、SHA 正确、端口正确、env 齐全）；指出任何"照着抄会出错"的地方。
- **留痕**：方案是否要求每阶段先写 `logs/actions.jsonl`、日志进 `logs/`、测试输入记录 SHA。
- **交接可读性**：假设你零上下文，按 §9 最短复现能否在 30 分钟内跑出 16K+nsys；列出卡点。
- **自洽性**：交接/方案/提示词三份文件的数字与结论是否一致（尤其 12.3%、0.9927 s、89.27 s、632872ac）。

---

## 8. 输出格式（强制，缺一项视为未完成）

1. **最终裁决**：`可执行 / 需修改后执行 / 不可执行` + 三句话理由（P0 是什么）。
2. **结论矩阵**：C1–C12 每行「判定 | 关键证据 | 替代解释是否排除」。
3. **数字复核表**：§3 的 12 项，每行「算式 | 你算出的值 | 文档值 | 一致?」。
4. **方案风险登记**：F1–F6 × 上述 10 问，每行「[P0/P1/P2] | 项 | 问题 | 证据 | 建议」。
5. **遗漏面表**：§6 的 20 项，每行「项 | 已覆盖/未覆盖/不适用 | 理由」。
6. **文档缺陷表**：断链、过期描述、自相矛盾、命令照抄会出错的地方。
7. **证伪实验**：至少 3 个"如果结论错，最可能错在哪"的检验（只读优先；需 GPU 的明确标注需用户批准）。

---

## 9. 完成定义（DoD）

- §4 的 12 条、§5 的 6×10 问、§6 的 20 项、§7 的 6 项，**全部有一行结论**。
- §3 的 12 个数字**全部复算过**。
- 每个 P0 必须给出具体修改点（`文件:行号` + 改法），不接受"建议优化"。
- 不出现"可能/大概/建议进一步观察"作为最终结论（可以作为过程描述）。

---

## 10. 附录：只读复算模板

```sql
-- 时间基准
select * from TARGET_INFO_SESSION_START_TIME;          -- (epoch_ns, UTC, local, ?)
-- 设备角色
select deviceId,count(*),sum(end-start) from CUPTI_ACTIVITY_KIND_KERNEL group by deviceId;
-- 预填窗口内核（窗口 = 日志里第 1 块 begin → 最后一块 checkpoint_end，相对 session start 的 ns）
select start,end,demangledName from CUPTI_ACTIVITY_KIND_KERNEL
 where deviceId=0 and end>? and start<? order by start;
-- 空档归因：下一 kernel 的 host launch 时间
select start,end,nameId from CUPTI_ACTIVITY_KIND_RUNTIME where correlationId=?;
-- 拷贝种类枚举
select * from ENUM_CUDA_MEMCPY_OPER;
```

```python
# 空档 + launch 对齐（GPU5）
ks=[(a,b,n) for a,b,n in cur.execute(
  "select start,end,demangledName from CUPTI_ACTIVITY_KIND_KERNEL "
  "where deviceId=0 and end>? and start<? order by start",(t0,t1))]
for i in range(len(ks)-1):
    gap=ks[i+1][0]-ks[i][1]
    if gap>20e6:
        corr=...      # 用 correlationId 关联 RUNTIME 表
        print(gap/1e6, ks[i][1]/1e9, ks[i+1][0]/1e9, launch_start)
```

```bash
# 只读现场核对
git -C /mnt/nvme/LLM/0925/fastllm status --porcelain=v1 | cut -c1-2 | sort | uniq -c
ss -ltnp | grep -E ':(8080|18081)'
nvidia-smi --query-gpu=index,memory.used --format=csv,noheader
sha256sum /mnt/nvme/LLM/0925/build/async-publish-20261022T0730Z/production/tools/ftllm/libfastllm_tools.so
```
