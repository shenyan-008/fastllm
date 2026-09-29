# AGENT_HANDOFF（2026-09-29 版）· SSD 持久前缀缓存写核心重写

> 交接时间：**2026-09-29 09:2x**（C2 节为 09:5x 追加）｜ 工作树 **`/mnt/nvme/LLM/0925/fastllm-ssd-rewrite`** ｜ 分支 **`feat/ssd-write-core-v4`** ｜ HEAD **`e58cd89ac72aabb84c28d8673212b63ddc819c8f`** ｜ base `a9020bef`（**41** 个提交）｜ 工作树 **不干净：有另一 AI 的未提交改动，见 C2 节（禁止丢弃/回退）** ｜ 库 sha256 **`217285518dd309d346c9778d4c39e128a9945c60d24b46548246f8dc932103de`**（该哈希对应 e58cd89a 时的构建；C2 节两处未提交改动尚未编译，接手后须重新 `make -j36 fastllm_tools` 并重算哈希）
>
> **本节取代下方 2026-09-28 的旧交接内容**（旧内容保留在文件后半部作为历史，当前状态一律以本节为准）。

## A. 一分钟状态

- **方案**：`fastllm/SSD_CACHE_REWRITE_PLAN.md`（v2.1 + §13.1/§15 修正 + **§21/§22 实测与意外发现**）。**它是方案不是实施授权**；非只读操作必须用户当条消息说"**批准**"。
- **目标（未达成）**：目标负载 0 丢点、`Capture` 不等后台、interval2048 单检查点 **≤1.72 s**（≥110 MB/s）、interval4096 ≥149 MB/s、旧 v3 兼容与完整恢复。
- **最新实测（v4，`diag-hashpool`，63 检查点）**：total 中位 **1736.8 ms**（min 1502.1 / max 2843.8，**34/63 超 1.72 s**）、提交段 **805.7**（object_verify 已归零）、**存储段 472.1（甲把摘要搬进池后 +248，待定位）**、linear 278.0、spec 157.5；32K 丢点 1/轮、排空 27.8 s；审计 3/3 通过。甲之前的基线：total 2185.0、提交段 1349.8、object_verify 597.3、存储 224.0。
- **可持续口径（§17.3 追加，已获批）**：32K/interval2048 实测 λ≈**1.380 s/检查点**、μ≈**1.737 s/检查点** → 每检查点净积压 0.357 s；**可持续线 = λ/1.2 = 1.150 s**，当时差 587 ms。**擦线过 1.72 s 不得称解决。**
- **门槛算术（已实算）**：2185.0 − 597.3 = **1587.7 ms → 落在 1.72 s 内**（再削装配拷贝约 80 ms → 约 1507 ms）。**这是推论，不是达标声明**；实现后必须重新采集验证。
- **仍未达标**：32K 每轮固定 3 次 `write_skipped`（host_budget，属 §7.4 的 D1 策略，**待用户选 A/B/C**）。

## A1. 缺口场景已补齐（2026-09-29 22:05）

已实测：16K/32K 基线、真 interval4096、重启命中（两组各一份）、**长输出 271 token + DFlash 接受率 45.31%/46.09%**、三路不同前缀 32K、**三路相同前缀 32K（第 2/3 路 cached=30720 全命中，新增提交 1/0）**、v3+strict、shutdown 检查。
仍未做：多模态三场景（wrapper 已写好 `测试/ssd_multimodal_round.py`，未跑通）、故障恢复注入（EIO/ENOSPC/掉电/ack 丢失）、队列与保留字节高水位/斜率采样、每性能行 3 轮、**P4 冻结后重跑全矩阵**、250K（需用户批准）。

## A1b. 优化进度（2026-09-29 23:2x，全部实测）

累计 **2185 → 约 1488–1533 ms（−700 量级）**：① 紧凑 JSON（转文字 245→210）提交 `680867f0`；② 一次装配（object_write 405→330）`74eb7fd3`；③ 字节移交 stage 27→0（total −28）`ca44c29c`；④ 前置拆分：linear+spec 593 = 打包 175 + **算摘要/暂存 417**（大头）`a5282457`。证据全部在 `evidence/`（352 文件），经验见 `EXPERIENCE.md`。
**下一步 ④**：粗分块并行哈希（1 次交接/区段）→ 三段重叠（K 槽位）→ 转文字与 I/O 重叠；设计与判据见计划 §23。

## A2. 证据与数据（2026-09-29 新增，勿删）

- **受版本控制证据**：`fastllm-ssd-rewrite/evidence/`（提交 `76f30897`）——`runs/<tag>/` 为 21 个 run 的元数据/日志/审计，`tools/` 为 runner/审计/多模态脚本副本，`docs/` 为项目根文档副本，`INDEX.md` 台账，`CHECKSUMS.sha256` 摘要。
- **raw 原始数据**：`fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/<tag>/`（约 135GB，含 cache 目录、mpstat/pidstat、server.log）——**用户明令禁止删除或丢失**；新增 run 后重跑归档脚本即可追加提交。
- 运行脚本已扩展：`--max-tokens`（长生成）、`--interval`（真 4096）、`--restart-hit`（重启命中）、`--requests-per-size/--same-prefix`（三路前缀）、`--shutdown-check`（原生排空）；多模态单轮 wrapper：`测试/ssd_multimodal_round.py`。

## B. 已完成（有提交与测试）

**甲与乙已完成**（`e342fdbe` 乙、`1954c31e` 甲存储侧、`728d45e6` 甲模型侧、`d609cf0a` 存储段计时）。

P0 快照/回退清单；P1 接口冻结+日志黄金文件+预算/FIFO 合同；P2 格式/tree/catalog actor/恢复/quota-GC/v3 只读 facade；P3 的模型 adapter、非阻塞 TryAdmit、生命周期、Python drain/版本接线、
§10.3/§10.4/§11.2/§11.4/§12/§13/§14（存储层计数，含 data/control 同步拆分、record_hash、metadata_encode/hash、ref_walk、precheck、actor queue/exec/cpu、object verify/write）、
§8 调度层去重（`Admission::Conflict`、waiter 终态、有界完成缓存+换代失效）、§6.1 `D2Stream`（**仅 CPU 可驱动**）。
CPU 套件 4/5 PASS；**第 5 个 `disk_prefix_cache` 的 `packedReadReuse` 是接手基线 `a9020bef` 就存在的失败**（`EXPERIENCE.md` 第 124 行），不是本次引入。

- **禁止 `/tmp` 已落成代码约束**（提交 `e58cd89a`）：4 个 SSD CPU 测试统一走 `VerifiedTempBase()`，`TMPDIR` 指向 `/tmp` 直接 `REFUSED` 退出；未设 TMPDIR 回退项目内当前目录。反射验证：`TMPDIR=/tmp` 时相关用例拒绝运行。
- **修了两处 CPU 测试链接图缺口**（同提交）：`disk_prefix_storage_test` 补 `OpenSSL::Crypto`；`disk_prefix_cache_test` 补 `disk_prefix_format_v4.cpp`/`legacy_v3_reader.cpp`/`storage_config.cpp`。**教训：修复前这两个目标的"PASS"来自无法重编的陈旧二进制，结论不可信；报告测试通过前必须确认目标能真正重新链接。**

## C. 未完成 / 待决策

1. **P3 的 D2H/hash 真机接线未做**（计划第 629 行 P3 必做项；目前只有机制 + CPU 测试）。**唯一有实测支撑的吞吐手段**。
2. **用户二选一的改法**（见方案 §22.4.4）：**甲**=逐对象复核移到固定哈希池并行（并完成 D2H/hash 接线）；**乙**=写侧复核默认关闭、`FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1` 可开。
3. **D1**：32K 过载策略 A/B/C（方案 §7.4，**执行 AI 不得自选**）。
4. **D2**：旧 v3 缓存根挂载路径（**必须用户给，禁止扫描磁盘猜**）。
5. **合同偏离待处理**：`targetStore`/`featuresStore` 是同一 root 上的两个实例、各一个 actor（方案 §6/第 250 行要求共用同一 root 的 CommitActor）——已核实，文本负载下无影响，多模态会争锁。
6. **P4 冻结已失效**（`p0-snapshot-20260928/p4-freeze-manifest.txt` 记的是 `4cd7688b`，早于之后 6 个提交）→ 收敛后**必须重做**。
7. **P5 只跑了 §17.2 七行中的第 1 行**（且那次是诊断、非冻结候选）→ 需跑满。
8. **P6 交付未开始**。
9. **计划外产物待批准删除**：`p0-snapshot-20260928/PLAN_STATUS.md`、`测试/ssd_audit_cache_v4.py`、`python-copies.sha256`、`source-untracked.sha256`、`syntax-check.sh`、`build-notes.txt`、28 个 `build-*.log`（均不在 git，删除不可恢复）。

## C2. 进行中（未提交，必须保留，禁止覆盖/回退）

> 更新时间 2026-09-29 09:5x：**工作树当前不干净**。有另一个 AI 正在同一 worktree 里实现方案 §22.4.4 的**方案甲（把逐对象复核移到固定哈希池并行）**——此判断为**推断**，依据是下面两处未提交改动的接口形状。

未提交改动（`git status --porcelain` 实测）：

- `include/utils/disk_prefix_write_coordinator.h`：`HashedChunk` 由"裸指针 + 调用方给 hash"改为**只有 `HashPackPool` 能构造**的持有型对象（`digest_`/`payload_`/`valid_`，只可移动、`Take()` 消费一次、`Valid()` 要求 64 位摘要且 payload 非空）；`HashPackPool` 新增 `TakeOrderedChunk(TicketId&, HashedChunk&, uint64_t)` 与 protected `MakeChunk`。
- `include/utils/disk_prefix_cache.h`：新增 `WriteSession::StoreVerified(prefix_write::HashedChunk &&)`（注明 v4 only），并 include `utils/disk_prefix_write_coordinator.h`。

**接手 AI 必须先做**：`cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite && git status --porcelain && git diff` 核对该两处是否仍在、是否处于半成品状态；**不得丢弃、不得 revert**；与自己的实现冲突时先报告用户。若对方已提交，则以 `git log --oneline -5` 的最新提交为准更新本节。

> **2026-09-29 追加（乙已完成，甲被阻塞）**：用户批准"**先乙后甲**"。
> - **乙 已完成并提交 `e342fdbe`**（只动 `src/utils/disk_prefix_cache.cpp` + `test/basic/test_disk_prefix_store_v4.cpp`）：v4 提交路径的逐对象重算 SHA256 **默认关闭**（摘要格式检查保留），`FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1` 可开且改为运行时读取；新增 `strictVerifyOffStillSafe` 用例，**实测**证明①默认关闭时 `object_verify_bytes=0`、②开关打开时 >0、③**盘上 payload 位翻转后 `Load` 必 fail closed（`v4_object_checksum`）**。`disk_prefix_store_test` 重新编译并 PASS。
> - **甲 被阻塞、不可由第二人同时动手**：当前 `include/utils/disk_prefix_write_coordinator.h`（另一个 AI 的未提交改动）已声明新的纯虚接口（`TakeOrderedChunk`/`MakeChunk`、持有型 `HashedChunk`），但 `src/utils/disk_prefix_write_coordinator.cpp` **尚未实现** → `make -j36 fastllm_tools` **报错**：`invalid new-expression of abstract class type HashPackPoolImpl / D2StreamImpl`。**因此现在无法产出可用的 `libfastllm_tools.so`，也就无法 GPU 验证。**
> - **后果**：`ctest -R disk_prefix` 里除 `disk_prefix_store`（本次重编）外，其余用例跑的是**陈旧二进制**，其 PASS **不可采信**；必须等甲落地、`fastllm_tools` 能重新链接后再全套复验。
> - **待用户裁决**：甲由谁做——若由原 AI 继续，第二人只做只读核对与文档；若要换人做，须先让原 AI 停手并明确接管这两个文件，**禁止两人同时改同一文件**。

## D. 铁律（违反=严重错误，历史已多次记录在 `EXPERIENCE.md`）

1. 只有**只读**免批准；其余一切等用户当条消息的"**批准**"二字。**批准仅对最近一次请求生效**；质问/反问/批评**不是**批准。
2. **不得由执行 AI 提出把计划必做项缩窄的选项**，也不得把"用户在问答里选的内容"当成执行授权（内容≠执行）。
3. **每个增量提交前必须输出"计划条款→是否满足→证据"逐条核对表**，不过不提交、不汇报完成（`EXPERIENCE.md` 第 173 行）。
4. **先量后改**：没有计时证据不得优化（方案第 823 行）。
5. 禁止：动 `master`、push、改线上库 `build-fastllm/`、`git add .`、把计划改动与产品代码混在一个提交、删除旧缓存、碰模型权重、`pgrep -f`/`pkill -f`。
6. 构建必须 `-j36` 满 CPU、仅 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。
7. **长任务一律后台跑（用户 2026-09-29 明确指令）**：GPU 采集、完整构建、批量分析等耗时命令必须用后台任务执行，不得让对话窗口空等；只在拿到结论时汇报一次。
8. **禁止写 `/tmp`（用户 2026-09-29 明确指令；已违规 4 次）**：临时产物、脚本中间结果、夹具一律落在项目内；SSD 测试已把该规则写成 `REFUSED` 退出；写脚本时禁止出现 `/tmp` 字面路径。
9. 汇报用简体中文、小白能懂；格式：结论→证据→缺口→下一步；区分「已验证」与「推断」。

## E. 常用命令

```bash
# 构建（工作树内）
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite && make -j36 fastllm_tools
# CPU 套件
ctest -R disk_prefix            # 4/5 PASS，packedReadReuse 为基线既有失败
./disk_prefix_store_test        # v4 存储核心
# GPU 采集（需用户"批准采集"；每次约 5–8 分钟、约 11 GB）
cd /mnt/nvme/LLM/0925 && \
SSD_RUN=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4 \
SSD_LIB=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so \
/home/sy/miniconda3/envs/fastllm5/bin/python 测试/ssd_write_acceptance.py \
  --tag <tag> --rounds 3 --sizes 16384 32768 --storage-version 4
# 诊断行：[Prefix SSD] v4-store-cum: …（含全部新计数）
```

## F. 主仓库状态（勿动）

`/mnt/nvme/LLM/0925/fastllm`：分支 `feat/ssd-prefix-cache`，HEAD `0441b654`；**未提交**：`AGENTS.md`(改)、`SSD_CACHE_REWRITE_PLAN.md`(改，含 §21/§22)、`EXPERIENCE.md`(未跟踪)。**这些改动是用户未提交的内容，未经批准不得提交、不得覆盖。**

## G. 新窗口接手提示词（可直接复制给下一位 AI）

~~~text
你接手 /mnt/nvme/LLM/0925 的 FastLLM SSD 持久前缀缓存"写核心重写"。先完整读以下文件，再动手：
1) /mnt/nvme/LLM/0925/AGENT_HANDOFF.md（2026-09-29 版，先读第 A–G 节）
2) /mnt/nvme/LLM/0925/fastllm/SSD_CACHE_REWRITE_PLAN.md 的 §0、§6.1、§7.4、§10–§17、§21、§22（§22.4 是已定位的性能结论，§22.5 是采集台账）
3) /mnt/nvme/LLM/0925/EXPERIENCE.md 的全部 ERR| 行（91 条，尤其最近 25 条全是本任务踩过的坑）
4) /mnt/nvme/LLM/0925/fastllm/AGENTS.md 与项目根 CLAUDE.md（行为边界、批准制、记录制度）

现状（务必自行只读核对，不要相信转述）：
- 工作树 /mnt/nvme/LLM/0925/fastllm-ssd-rewrite，分支 feat/ssd-write-core-v4，HEAD e58cd89ac72aabb84c28d8673212b63ddc819c8f，base a9020bef，41 个提交。**工作树不干净**：`include/utils/disk_prefix_write_coordinator.h` 与 `include/utils/disk_prefix_cache.h` 有另一个 AI 的未提交改动（正在实现方案甲的哈希池持有型 `HashedChunk` + `StoreVerified`，详见本文件 C2 节）——**先 git status/git diff 核对，禁止丢弃或 revert**。
- 库 build-rewrite/tools/ftllm/libfastllm_tools.so，sha256 217285518dd309d346c9778d4c39e128a9945c60d24b46548246f8dc932103de。
- 主仓库 /mnt/nvme/LLM/0925/fastllm（分支 feat/ssd-prefix-cache，HEAD 0441b654）有用户未提交改动：AGENTS.md、SSD_CACHE_REWRITE_PLAN.md、未跟踪 EXPERIENCE.md —— 未经批准不得提交/覆盖。
- CPU 套件 ctest -R disk_prefix 为 4/5 PASS；失败项 disk_prefix_cache 的 packedReadReuse 属接手基线既有失败（EXPERIENCE.md 第 124 行），不是本次回归。注意：报告任何测试结果前，先确认目标能真正重新链接（历史上曾出现"陈旧二进制 PASS"）。

任务目标（方案 §0/§17.3）：目标负载 0 丢点、Capture 不等后台、interval2048 单检查点 ≤1.72 s、interval4096 ≥149 MB/s、旧 v3 兼容与完整恢复。
最新实测（54 检查点中位，tag diag-actor-inner，方案 §22.4）：total 2185.0 ms；提交段 1349.8；actor_exec 1006.8（actor_queue 仅 0.1）；object_verify_ms 597.3（元凶：提交路径逐对象重算 SHA256，纯 CPU、非排队非抢核，actor_cpu 946.2）；object_write_ms 405.0；metadata_encode_ms 216.2；存储 224.0；linear 376.7；spec 217.5；D2H 24.9。
门槛算术：2185.0 − 597.3 = 1587.7 ms，落回 1.72 s 内（推论，须实现后重新采集验证，未验证前不得声明达标）。
另：32K 每轮固定 3 次 write_skipped（reason=host_budget），对应方案 §7.4 的 D1 策略，需用户拍板。

下一步按计划顺序（不得自选、不得缩项、不得把计划必做项做成半成品）：
1) 等用户从方案 §22.4.4 二选一：甲=逐对象复核移到固定哈希池并行并完成 §6.1 的 D2H/hash 真机接线；乙=写侧复核默认关闭、FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1 可开。两案都必须遵守 §0 第 4 条（不得降低校验能力），实现后重新采集验证。
2) 取得用户 D1（32K 过载 A/B/C）与 D2（旧 v3 根路径）决策。
3) 处理已核实的合同偏离：targetStore/featuresStore 是同一 root 上两个实例、各一个 actor（违反 §6/第 250 行要求共用同一 root 的 CommitActor）——先按计划决定是否合并。
4) 收敛全部产品改动后重做 P4 冻结（旧 p4-freeze-manifest.txt 记录的是 4cd7688b，已失效），再跑满 §17.2 七行矩阵，最后 P6 交付。
5) 计划第 629 行 P3 仍欠 D2H/hash 真机接线（目前只有 D2Stream 机制 + CPU 测试）。

铁律：
- 只有只读操作免批准；改文件/编译/起服务/提交/删除都要用户当条消息说"批准"；质问、反问、批评都不是批准；批准仅对最近一次请求生效。
- 不得由你提出把计划必做项缩窄的选项；不得把"用户在问答里选项的选择"当成执行授权（内容≠执行）。
- 每个增量提交前先输出"计划条款→是否满足→证据"逐条核对表，不过不提交、不汇报完成。
- 先量后改：没有计时证据不得优化。
- **禁止写 /tmp**（用户硬性指令，已违规 4 次）：脚本中间结果、夹具、日志一律落项目内；SSD 测试已把该规则写成 REFUSED 退出。
- 禁止动 master、push、改线上库 build-fastllm/、git add .、把计划改动与产品代码混提交、删旧缓存、碰模型权重、pgrep -f/pkill -f。
- 构建用 -j36 满 CPU、仅 SM75；GPU 采集需用户单独"批准采集"（每次约 5–8 分钟、约 11 GB，命令见交接单 E 节）。
- 汇报用简体中文、小白能懂；结论→证据→缺口→下一步；区分已验证与推断，禁止谎报；未验证不得称达标。

请先只读核对上面每一条（HEAD、库哈希、测试是否能重新链接、未提交改动、GPU/端口空闲），把不一致处报告给用户，然后等用户指令；不要擅自开始任何非只读操作。
~~~

---

# 历史交接（2026-09-28，已被上文取代）

# AGENT_HANDOFF · SSD 持久前缀缓存「写盘优化」交接单

> 交接时间：2026-09-28 07:1x ｜ 交接时 HEAD = `a9020bef` ｜ 工作区干净 ｜ 库 sha256 = `5fd693180efd21429960429eb52188480f7f8924cc28d39fc6e5f8e245992832`
> 本文件是**接手 AI 的启动指令**，请先完整读完再动手；所有数字都有出处（日志/工具输出/独立审计）。

---

## 0. 铁律（违反即视为严重错误）

1. **工作对象**：项目根 `/mnt/nvme/LLM/0925`（**不是 git 仓库**）；目标仓库 `/mnt/nvme/LLM/0925/fastllm`，分支 **`feat/ssd-prefix-cache`**。
2. **永远不许**：把该分支并入/切换 `master`、改 `master`、改 `build-fastllm/`（线上库）、push 到 `origin`（那是上游作者仓库）。
3. **批准制**：只有**只读操作**免批准；其它一切（改文件、编译、起服务、提交、回退、删除）必须等用户在**最近一条消息**里说出"**批准**"二字。用户说"落盘"= 追加 `EXPERIENCE.md` **并且** git 提交（`EXPERIENCE.md` 追加本身默认允许）。
4. **破坏性操作**（删除/覆盖/回退/reset）先列**影响范围清单**并单独取批准；回退前先声明回退路径与回退提示词。
5. **不可省略的自检**：动手前先 grep `EXPERIENCE.md` 的 `ERR|` 记录避开同类错误；结论必须带工具证据，区分「实测」与「推算」；禁止编造。
6. **收尾纪律**（每次实测后立即执行）：优雅停服 → 校验 `ftllm 进程=0`、`8080 无监听`、10 卡显存全 0；日志留存到 `build-ssd/run-*.log`。
7. **进程清理禁止自匹配**：用 `pgrep -x ftllm` / `ps -eo comm`，**禁止** `pgrep -f '...'`/`ps|grep`（历史上已因此误杀自身 5 次）。
8. **一切中间产物只允许落在项目目录内**（禁止 `/tmp` 之类越界写入）。
9. 面向用户只用**简体中文 + 小白能懂的话**；汇报格式：结论 → 证据（文件:行/日志/数值）→ 缺口与风险 → 下一步待批准项。

---

## 1. 任务与「解决」的判据

- **主任务**：优化 SSD 持久前缀缓存的**写盘吞吐**（写盘是后台单线程 worker，不拖慢当前请求，但决定"检查点会不会被丢弃"→ 决定缓存命中率）。
- **用户最终目标（尚未达成）**：实现真正的多并发 + 平均预填充 >1600 tok/s、平均输出 >80 tok/s。
- **写盘验收判据（"不丢检查点"）**：单检查点写盘 ≤ **产生节拍 1.72 s**（实测节拍，见 `EXPERIENCE.md` 第 69 行）→ 等效吞吐 **≥110 MB/s**（4096-token 检查点需 ≥149 MB/s）。
- **当前**：读路径**已解决**（读盘 16.8 s→2.7 s，5.74×，提交 `d6894e14`）；写盘**未解决**：基线 1905 ms/检查点 = **99 MB/s，差 1.11×**。
- **最终判据尚未取得**：长上下文（32K/256K）+ 并发负载下 `write_skipped` 是否持续为 0 —— 目前的实机测试都是短上下文，**不足以下结论**。

---

## 2. 环境与基线（动手前先核对，不一致先报告）

| 项 | 应有值 |
|---|---|
| 分支 / HEAD | `feat/ssd-prefix-cache` / **`a9020bef`**（`master..HEAD` = **8** 个提交） |
| `master` | `9cc7d069`（**未动**） |
| 工作区 | **0 项改动**（`git status --porcelain` 为空） |
| 线上加载库 | `build-ssd/tools/ftllm/libfastllm_tools.so`，sha256 `5fd693180efd21429960429eb52188480f7f8924cc28d39fc6e5f8e245992832`（= S1 版；重跑 `make` 应 0 编译动作） |
| 回退点 | 标签 `ssd-prebaseline-20260927` → `7f222376`；`95a05e7b` = S0；**`a9020bef` = S1（当前基线）** |
| 备份 | `backup-20260927/`（42 项 + `MANIFEST.sha256` + `fastllm-feat-ssd-prefix-cache.bundle`，`sha256sum -c` 全过） |
| 记录 | `/mnt/nvme/LLM/0925/EXPERIENCE.md`（113 行，`ERR|` 必读） |

提交链（新→旧）：`a9020bef`(S1) → `95a05e7b`(S0) → `7f222376`(可配参数) → `5b8ecffa`(Import 计时) → `d6894e14`(按需读) → `ce331c4d`(模型接线) → `967ce394`(Python/C 接口) → `3f6ec055`(缓存本体+third_party)

---

## 3. 已完成的写盘工作（事实 + 实测数据）

### 3.1 已提交
- **S0 `95a05e7b`**：在 `StoreBytes`/`Flush`/`IndexPacked` 加"调用次数 + 累计字节 + 分段计时"（只计数不改逻辑），输出 `[Prefix SSD] store-profile: …` 一行/检查点。
- **S1 `a9020bef`**：去掉**重复 SHA256**，两处改动且**不动磁盘格式**：
  1. `Append` 新增 `outHash` 出参返回已算好的记录摘要，三个调用方（`Flush` / 事件记录 / 压缩路径）复用；
  2. `IndexPacked` 的逐对象二次哈希**默认关闭**（改结构校验：摘要格式/长度/边界/覆盖）；要恢复写盘时重算就设 `FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1`。
  - 实测：每检查点 **3027 → 1905 ms（−37%）**；`digest_index` 80→0 次；`flush_ms` 2088→954 ms。

### 3.2 已排除（都实测过、都已回退）
| 方案 | 实测结果 | 结论 |
|---|---|---|
| **S2** 拉大 packed 记录（`BatchBytes` 32→128 MiB、`PendingBytes` 16→96 MiB）减少刷盘次数 | flush 19→3~4 次，但 total **1906→2067 ms（+8.5%）** | 变慢，已回退（`git checkout --` 两文件） |
| **D1** 多写盘 worker（2 个） | 正确性全过（独立审计 3/3、命中全中），但 total 1905→1896 ms（−0.5%） | 短负载下**无收益**（写盘空闲率 92%、队列从不超过 1 job），按用户决定已回退 |

### 3.3 S1 现状的实测账（12 样本中位，2048-token 检查点）
```
每检查点实际写入 = 179.75 MiB（KV 64.00 + linear 75.75 + spec 40.00）
export 分段: store 567 / linear 742 / spec 440 / commit 119 / d2h 17  → total 1905 ms（99 MB/s）
store-profile: hash_store(StoreBytes 逐对象) 601 ms ; flush 954 ms（含 Append 记录级摘要 ≈585 ms + 19 次事务/锁/DB/容器写 ≈370 ms）
               copy 25 ms ; alloc 16 ms ; FindObject 27 ms ; digest_index 0
SHA256 是**计算受限**：实测 315 MB/s（单核 openssl 上限 475.6 MB/s；内存 memcpy 16.1 GB/s）
```
**剩余大头 = 两遍 SHA256（StoreBytes 601 + Append 记录摘要 585 ≈ 1186 ms，占 62%）**；其余为 flush 的逐字节/事务开销（≈370 ms）、打包（≈120 ms）、拷贝/分配/DB（≈68 ms）。

### 3.4 检查点完整性已验证（可放心作基线）
- 独立审计脚本 `测试/ssd_audit_cache.py`（**不经过程序本身**）：对 S1 三个缓存目录，逐对象从容器重算 SHA256（721.1 MiB/目录）+ 逐记录 magic/CRC32/整记录摘要 + refs/state 一致性 → **3/3 全部通过**。
- 功能验证：**严格校验模式**（`FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1`）重启同一目录重放三场景 → `restored 2048/2048/4096`、`multimodal restore spans=1`×3、校验报错 0。

---

## 4. 关键代码地图（行号基于 `a9020bef`）

`src/utils/disk_prefix_cache.cpp`
- `:70` `StrictVerifyEnabled()`（读 `FASTLLM_PREFIX_CACHE_STRICT_VERIFY`）
- `:693` `Append(db, kind, sequence, payload, outHash=nullptr)` —— **唯一的记录级摘要计算点**（S1 关键）
- `:730` `IndexPacked(...)` —— 逐对象校验（默认只做结构校验）
- `:1237` `DiskPrefixCache::StoreProfile(bool reset)` —— 诊断计数导出（`thread_local` 之前曾用于 D1，**当前是普通全局**）
- `:1325` `WriteSession::StoreBytes(...)` —— 逐块 `read → Digest → 去重(DB) → pending`；`chunkLimit = min(ChunkBytes=8 MiB, capacity)`
- `:1413` `State::Flush()` —— 组装合并记录（8+72*count+pendingBytes）→ `EnsureBudget` → `.metadata LOCK_EX` → `Append` → 一个事务里 `IndexRecord/IndexPacked/SetMeta/Consume`
- 常量：`PendingBytes = 16 << 20`（`:83`）；`BatchBytes = 32 << 20`、`ChunkBytes = 8 << 20`（`include/utils/disk_prefix_cache.h:25/30`）

`src/models/qwen3_5_persistent.inc`
- `:11/:20/:29` `HostLimit()` / `CheckpointInterval()`（默认 2048）/ `CheckpointJobsLimit()`（默认 2）
- `:462` `SaveLinear`（`isLinearAttentionTransposed` 分支是逐元素 memcpy —— 实测**不是**瓶颈）
- `:892` `Export(Job&, buffer, stream)` —— 写盘五段（d2h/store/linear/spec/commit）
- `:1024-1040` `store-profile` 打印；`:1046` `Work()`（**单 worker 线程**，`std::thread worker`）

`tools/fastllm_pytools/persistent_prefix.py:64` 执行字段分类表（**只加 CLI 参数而不登记这里，服务会启动即失败**）

---

## 5. 剩余候选（未做）与建议顺序

| 候选 | 内容 | 预期（推算） | 风险 |
|---|---|---|---|
| **长上下文压测（建议先做）** | 单请求 ~32K token（`测试/prompt.txt` 取约 130 KB），配置 `interval 2048 + jobs 8 + host_limit_mb 2048`（= 历史 `run-cfg3`），看 `committed` 与 `write_skipped` | 拿到"到底还丢不丢"的真实缺口 | 低（只测不改） |
| **D2** KV 循环流水线 | K 个 pinned buffer + 哈希线程池 + 按序消费，把 64 次 KV 的 `read+Digest`（≈568 ms）与 D2H/DB/JSON 重叠 | 最多 −400 ms | 中高（buffer 生命周期、stream 顺序） |
| **D3** 改记录级摘要语义 | 记录头摘要改为覆盖对象表 / 对象哈希的 Merkle 根 | **−585 ms** → ≈1320 ms（143 MB/s） | 高（**改磁盘记录语义**；需评估 RebuildIndex 的"撕裂记录"检测取舍） |

**注意**：`S3b「分块并行哈希」已被证伪**（每次 `StoreBytes` 调用只带 1.00 MiB ⇒ 每次只有 1 块，80% 的哈希在"单块调用"里，块内并行收益≈0）——不要再重复这条路。

---

## 6. 复现命令

### 6.1 编译
```bash
cd /mnt/nvme/LLM/0925/fastllm/build-ssd && make -j36 fastllm_tools
# 校验：EXIT=0、error=0；lib mtime 晚于源码；重跑 make 应 0 编译动作
```

### 6.2 部署（写阶段/命中阶段共用，只换缓存目录与日志名）
```bash
cd /mnt/nvme/LLM/0925/fastllm
CUDA_VISIBLE_DEVICES=0,1,2,3,4 CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONPATH=/mnt/nvme/LLM/0925/fastllm/build-ssd/tools:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages \
PYTHONUNBUFFERED=1 FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_ACTIVATE_NUMA=ON FASTLLM_NUMA_THREADS=27 FASTLLM_DFLASH_DRAFT_DEVICE=4 \
FASTLLM_CUDA_DFLASH_TP_BACKBONE=force FASTLLM_MULTIMODAL_PREFIX_CACHE=1 FASTLLM_CUDA_SERVING_WARMUP=1 \
/home/sy/miniconda3/envs/fastllm5/bin/ftllm server /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --tp 0,1,2,3 --gpu_mem_ratio 0.96 --kv_cache_dtype fp8_e4m3 --prefix_cache true \
  --prefix_cache_dir <全新目录> --prefix_cache_disk_gb 64 --prefix_cache_restore_policy always \
  --prefix_cache_checkpoint_interval 2048 --prefix_cache_checkpoint_jobs 8 --prefix_cache_host_limit_mb 2048 \
  --speculative_algorithm dflash --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g --max_batch 8 --model_name Qwen3.8-27B-FP8 --low_gpu_mem \
  --host 0.0.0.0 --port 8080 > build-ssd/run-<标签>.log 2>&1 &
```
- **缓存目录必须全新**（库内容变了 → 旧目录 identity 失效，复用会全 miss，别误判成"坏了"）
- 启动就绪标志：日志出现 `Uvicorn running on http://0.0.0.0:8080`（约 70–110 s）
- 停服：`kill -TERM $(pgrep -x ftllm)` → 等 15–20 s → 校验 0 进程/0 显存

### 6.3 测试脚本（都在 `/mnt/nvme/LLM/0925/测试/`）
- `ssd_multimodal_3scenes.py --phase write|hit`：三场景（图在首/中/尾轮）写盘与命中重放；判据 `restored 2048/2048/4096` + `multimodal restore: spans=1` + 接口 `cached` 一致
- `ssd_speed_ab.py --tag H|M`：`always`(H)/`never`(M) 两服务对照，出 TTFT/总耗时 JSON
- `ssd_output_ab.py --tag H|M`：输出 sha256 逐字节比对
- `ssd_stage4.py --case pos|big --phase write|hit`：位置互斥性与长请求 TTFT
- **`ssd_audit_cache.py <缓存目录…>`**（本次新增，只读）：独立完整性审计（逐对象 SHA256 / 逐记录 magic+CRC+摘要 / refs 一致性）

### 6.4 建议的验证组合（每次改动后）
1. 3 轮写阶段（3 个全新目录）→ 取 12 样本中位比较 total 与 `store-profile` 计数
2. `python3 测试/ssd_audit_cache.py <3 个目录>` → 必须 3/3 通过
3. 重启第 3 个目录跑 `--phase hit` → 三场景必须全中
4. 关键改动再加一次 `FASTLLM_PREFIX_CACHE_STRICT_VERIFY=1` 的重启命中
5. 收尾清零校验 + 把结论追加进 `EXPERIENCE.md`（并刷新 `backup-20260927/`）

---

## 7. 踩过的坑（务必避开；详见 `EXPERIENCE.md` 的 `ERR|`）

1. **未量化就改代码**：S2（减少刷盘次数）实际变慢 8.5%；S3a（增量摘要）把"读"的成本当成"算"的成本（实测哈希是计算受限，315 MB/s ≪ 16 GB/s），真实收益只有 ~12–35 ms。
2. **先验并行粒度**：S3b 假设"80 个分块可并行"，实际每次调用只 1 块 → 收益≈0。
3. **短负载验证不了并发**：D1 在短测试里测不出收益（写盘空闲率 92%）——并发/吞吐类改动必须在目标负载下测。
4. **export-profile 的四段不是严格划分**：同一份工作量会随实现位置在 store/linear/spec/commit 之间"搬家"，跨版本比较必须看 `total` 与插桩计数。
5. **审计脚本别猜格式**：记录 magic 是 `FLKV3L01`（我一度写成别的，导致 77/80 条记录"报错"）——审计失败先怀疑自己的假设。
6. **不要把"记录"当"批准"**；不要擅自回退、不要擅自改代码、不要动 `master`/线上库/`origin`。
7. **越界写** `/tmp` 已被记过；**自匹配 pkill** 已被记过 5 次。
8. 历史遗留：① linear「分块转置」与「读路径 JSON 优化」两处代码**已永久丢失**（未提交就被回退，git/备份/dangling 对象里都没有）——不要再去找，需要就重写。

---

## 8. 下一个决策点（等用户批准）

- **A（推荐）**：先跑长上下文压测（32K 单请求，`interval 2048 + jobs 8 + host_limit 2048`），拿到 `committed` / `write_skipped` 的真实缺口，再决定要不要动 D2/D3。
- **B**：直接做 D2（KV 循环流水线，预计 −400 ms，中高风险）。
- **C**：直接做 D3（改记录级摘要语义，预计 −585 ms，改格式，需先评估 RebuildIndex 取舍）。
- 无论选哪个，都必须：先声明回退路径 → 实测 ≥3 样本 → 独立审计 → 命中回归 → 收尾清零 → 记录落盘。

---

## 9. 本次交接新增/改动的文件

- 新增 `测试/ssd_audit_cache.py`（独立完整性审计工具，已实测可用）
- 新增 `AGENT_HANDOFF.md`（本文件）
- 代码无改动（工作区 0 项；库 = S1 版 sha `5fd693180efd2142…`）
