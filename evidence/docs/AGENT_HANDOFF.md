# AGENT_HANDOFF（2026-09-30 版）· SSD 持久前缀缓存写核心重写

> 交接时间：**2026-09-30 18:5x**｜工作树 **`/mnt/nvme/LLM/0925/fastllm-ssd-rewrite`**｜分支 **`feat/ssd-write-core-v4`**｜
> 上一提交 **`5e81c371`**（base `a9020bef`）｜**master 未动**｜
> 库 **当前 `9fc4477a8fa1a0a60ba65e28dd4e94fbe4b6847c8b9c53fe83f863d50b3c8235`**（18:30 构建 = 备菜流水线 + 三修复 + SELFCHECK 清单校验）；
> **⚠️ 写路径 A/B 实测的那个候选是 `aad44cf04f64008cc586240e83cb3de22a681b962445fef6948b367b0cc862e3`（18:14，不含 SELFCHECK）**——按计划"改过产品后旧矩阵不得继承"，冻结前必须在同一库上重跑对照。
> 本次已把工作树改动**本地提交**（C1 产品 / C2 测试与构建 / C3 证据与文档副本，见 `git log --oneline -5`；不 push、不动 master）
> 本文件为**工作记录**（项目根 `/mnt/nvme/LLM/0925` 不是 git 仓库）；受版本控制的副本在 `fastllm-ssd-rewrite/evidence/docs/`。

## A. 一分钟状态

- **方案**：`/mnt/nvme/LLM/0925/fastllm/SSD_CACHE_REWRITE_PLAN.md`（§16 P0–P6 是唯一进度标尺；§17.1 CPU/故障、§17.2 七行矩阵、§17.3 硬门槛；§23 提速设计三条）。**方案不是实施授权**：非只读操作必须用户当条消息说"**批准**"。
- **目标（计划 §0/§17.3）**：目标负载 **0 丢点**、Capture/请求路径不等后台、interval2048 单检查点 **≤1.72 s**、可持续 **μ ≤ λ/1.2 ≈1140 ms** 且尾部 max 不超线、真 interval4096 **≥149 MB/s**、旧 v3 兼容与完整恢复。250K 只在全部前置通过且用户批准后跑一次。
- **写盘提速：计划内三项全部完成（§23）**，实测（同机、同配置、串行、无 CPU 采样）：
  | 候选 | 写路径 total 中位 | P95 | max |
  |---|---|---|---|
  | 修复前 `44e04ed8` | 766.4 ms | 1073.2 | 1116.7 |
  | 清单修复后 `2486388a` | 844.9 ms | 1128.4 | 1159.0 |
  | **备菜流水线 + 三修复 `aad44cf0`** | **533.0 ms** | **565.5** | **594.2** |
  提交段 **314.4 → 13.6 ms**；后台 `prep_exec`≈236.6 ms/检查点、`prep_max_depth`=2、`actor_exec`≈319 ms/检查点 ⇒ 消费 ≈319 ms vs 生产节拍 ≈1380 ms（**3.6× 余量**）；3 轮 **`write_skipped` 全空（0 丢点）**、审计 3/3 通过。
  **口径纪律**：端到端请求耗时几乎未变（32K 20.50–20.52 s vs 修前 20.61–20.69 s），−36.9% 是**写路径**降幅，**不得说成"请求快 37%"**。
- **正确性**：P0"只命中 2048"已修并真机验证（命中 **14336 / 30720**，`lookup failed=0`、`SELFCHECK 22/22`）。
- **仍未完成**：P4 候选冻结、§17.2 七行矩阵、P6 交付；真 interval4096 未在当前候选上测；模型层 `HOST_LIMIT_MB` 准入无 CPU 单测；短写工具新挖出的 (a)(b) 两个产品问题未处置。

## B. 已完成（有证据）

- **P0**：隔离 worktree / 基线快照 / 回退清单。
- **P1（缺口已关）**：
  - 9 个 **v4 记录级 failpoint 调用点**（`v4_data_write_before`/`v4_data_synced`/`v4_prepare_before`/`v4_prepare_after`/`v4_commit_before`/`v4_commit_after`/`v4_sqlite_commit_before`/`v4_sqlite_commit_after`/`v4_ack_before`；只在定义 `FASTLLM_DISK_PREFIX_CACHE_TESTING` 的测试构建生效）+ 用例 `v4FailpointsRecoverWithoutPhantoms`（`FASTLLM_TEST_ONLY_FAILPOINTS=1`）。
  - **系统调用级注入 68/68 判据通过**（`evidence/p1-failpoints-20260930/p1-syscall-failpoints.sh`）。
  - **短写/半截记录**：新注入器 `shortwrite-inject.c`/`libinject-shortwrite.so` + `shortwrite-scenarios.sh`（9 场景 95 判据，脚本级 0 失败），**修复①实测生效**（截回写前长度、无残尾、`RebuildIndex ok=1`、无 `CorruptControl`、序号严格递增）。
  - **HostLimit 贴下限/无死锁**：新用例 `test/basic/test_disk_prefix_hostlimit.cpp`（4 例 + 看门狗）→ `PASS`；`prep_max_depth=2`、淘汰**可见地**报 `v4_root_missing`、预算贴下限仍有完成窗口、硬拒绝必报 `v4_quota_exceeded`、背压把队首失败点名带出。
- **P2**：格式/tree/catalog actor/恢复/quota-FIFO/v3 只读 facade；独立审计补上"**状态引用 ⊆ root 清单**"（`测试/ssd_audit_cache_v4.py` + 反例构造器 `ssd_make_missing_manifest_case.py`；历史坏缓存 `lookup-diag` 判 FAIL `missing_refs=8064`，修复前 20/22 root 不完整）；**SELFCHECK 也补上同一检查**（`SelfCheckManifest()` 可被反例断言：正例 `missing=0`、反例 `missing=1` 并指名）。
- **P3**：模型 adapter、`TryAdmit`、D2H+hash、**备菜流水线**（状态 Json + 暂存分块交后台，唯一 prep 线程 + FIFO 深度 2，预检/序列化/摘要/描述符/装配/清单登记全在后台，投递给唯一写盘 actor）。
- **三个恢复缺陷已修并验证**：①同步失败→序号复用→整份日志不可重建（失败即 `ftruncate` 截回写前长度）；②Compact rename 后目录 fsync 失败→跳过重建（改为可见告警但**重建照跑**）；③COMMIT 已同步但 SQLite 未提交→重开不自查（新增 `meta['log_bytes']` 投影水位 + 6 处日志追加点统一 `RefreshLogWatermark()`，`Open` 水位不符即自动重建、失败 fail-closed）。
- **回归**：`ctest -R disk_prefix` = **5/6 通过**；唯一失败 `disk_prefix_cache` 的 `packedReadReuse` 已逐字核实为**基线既有失败**（断言与 `EXPERIENCE.md:124` 一致，base `a9020bef` 即失败）。

## C. 未完成 / 待处置

1. **P4 候选冻结**（旧 `p0-snapshot-20260928/p4-freeze-manifest.txt` 记 `4cd7688b` 已失效）：改动收敛后重做，产出 head/base/库 sha/`git ls-files` 逐文件 sha。
2. **§17.2 七行矩阵**（约 15%）：文本 16K/32K 已干净 3 轮；**真 interval4096 未在当前候选测**（历史两次用的是旧库 `23e170364679`）；多模态首/中/尾从未跑通；v3+strict、三路同/异前缀行的候选版本不统一。
3. **模型层 `FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB`(2048MiB)/`write_skipped` 准入无 CPU 单测**（只在模型层 `qwen3_5_persistent.inc:23-25,990-994,1132-1134`），只能靠真机采集。
4. **短写工具挖出的两个产品问题（未修）**：
   - **(a)【既有语义缺陷】**失败点在第 4 条 METADATA 时 `CommitCheckpoint` 报失败但 COMMIT 已发布 → target 仍可 Load、SQLite 投影撕裂（`roots_live=1 / checkpoints=0`）；用**旧**注入器同点复现 ⇒ 与短写无关。**建议修**：COMMIT 既已持久化，就必须补齐描述符或补 ERASE 退休该根。
   - **(b)【双重故障残余风险】**回滚 `ftruncate` 也失败时，200 字节残尾（含完整 128B 记录头）留在盘上 → 之后追加 → `RebuildIndex` 永久失败 `v4_control_record_digest`。**加固或明确接受**（写进局限清单）。
5. **待用户拍板（执行 AI 不得自选）**：**D1** 过载策略 A/B/C（§7.4）；**D2** 旧 v3 根挂载路径（禁止扫盘猜）；**同 root 双 actor** 合同偏离（D 不合并 / A 按 root 共享 / C 各用各 root；已核实 `imageStore/featuresStore` 当前是**死代码**，零可观测影响）；**多模态三场景是否现在跑**；**imageStore 是否废弃**。
6. **计划外但可继续挖的提速空间**：请求线程仍剩 `linear 253.9 + spec 153.4 = 407 ms`（其中**等哈希池 146.4 ms**）、`store 68.8 ms`；§23 无此条目，属**新增优化**，需用户批准且"先量后改、实测更快才保留"。
7. **工作区残留**：`evidence/list-fix-20260930/disk_prefix_cache.cpp.postfix`（来历不明，待定：移动/删除/保留不提交）；`/mnt/nvme/LLM/0925/.scratch-hostlimit`（空目录）。

## D. 铁律（违反=严重错误，历史已多次记录在 `EXPERIENCE.md`）

1. 只有**只读**免批准；其余一切等用户当条消息的"**批准**"二字；**批准仅对最近一次生效**；质问/反问/批评/选项选择都不是批准。
2. **不得由执行 AI 提出缩窄计划必做项**；"用户在问答里选的内容"≠执行授权。
3. 每增量提交前输出"**计划条款→是否满足→证据**"核对表；不过不提交、不汇报完成。
4. **先量后改**：没有计时证据不得优化；**收益只能端到端实测**，换算值必须标注"估算"。
5. 禁止：动 `master`、push、改线上库 `build-fastllm/`、`git add .`、`git add` 混装无关改动、改写历史、删旧缓存/证据、碰模型权重、`pgrep -f`/`pkill -f`。
6. **禁止写 `/tmp`**（测试已写成 `REFUSED` 退出）；临时产物一律项目内。
7. 构建：`make -j36`、**仅 SM75**（`CMAKE_CUDA_ARCHITECTURES=75` → CUDA flags 实测 `arch=compute_75,code=[compute_75,sm_75]`）；**同一 build 目录同时只允许一个 make**；长构建用**脱离会话**（`setsid nohup`）避免被消息打断杀掉，**报告测试结果前先确认二进制 mtime 已更新**（防"陈旧二进制 PASS"）。
8. 开发阶段 SSD 缓存目录是**一次性产物**：不救旧缓存、不兼容旧根、不补旧清单（删除仍需批准）。
9. 汇报用简体中文、小白能懂：**结论→证据→缺口→下一步**，区分「已验证」与「推断」。

## E. 常用命令

```bash
# 构建（长任务用 setsid nohup 脱离会话；日志落 evidence/）
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite && make -j36 fastllm_tools disk_prefix_store_test disk_prefix_cache_test disk_prefix_hostlimit_test
# CPU 测试（TMPDIR 必须项目内）
TMPDIR=$PWD/p1-failpoint-tmp FASTLLM_TEST_ONLY_FAILPOINTS=1 ./disk_prefix_store_test
TMPDIR=$PWD/p1-failpoint-tmp ./disk_prefix_hostlimit_test
TMPDIR=$PWD/p1-failpoint-tmp ctest -R disk_prefix
# 故障注入重放
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/evidence/p1-failpoints-20260930 && RUN_ID=my-run bash p1-syscall-failpoints.sh
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/evidence/p1-failpoints-20260930 && RUN_ID=my-run bash shortwrite-scenarios.sh
# 真机采集（GPU 只准 5–9、一次一个服务器；不采样；长任务脱离会话）
cd /mnt/nvme/LLM/0925 && SSD_RUN=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4 \
 SSD_LIB=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so \
 SSD_GPU_GROUP=1 SSD_PORT=8081 SSD_HASH_MODE=pool4 SSD_CPU_SAMPLE=0 \
 /home/sy/miniconda3/envs/fastllm5/bin/python 测试/ssd_write_acceptance.py --tag <新tag> --rounds 3 --sizes 16384 32768 --storage-version 4
# 真 interval4096（尚未在当前候选上跑过）
SSD_INTERVAL=4096 ... 同上（--interval 4096）
# 独立审计
python3 -B /mnt/nvme/LLM/0925/测试/ssd_audit_cache_v4.py <cache目录>
```

## F. 证据位置与回退

- 原始缓存/日志（**禁止删**）：`build-rewrite/ssd-throughput-v4/{postfix-ab-1,clean-postfix-1,d2w-pool4,mon-post,list-fix,lookup-diag,...}`
- 本次注入与验证：`evidence/p1-failpoints-20260930/`（`REPORT.md`、`REPORT-torn.md`、`p1-syscall-failpoints.sh`、`shortwrite-scenarios.sh`、`logs/`、`logs-torn/`、`precommit-state.txt`）
- 备菜流水线回退：`build-rewrite/prep-pipeline/rollback/README-rollback.md`（`disk_prefix_cache.cpp.pre` == `5a15c8e9…`）
  ⚠️ **`src/utils/disk_prefix_cache.cpp` 不能直接 `git checkout --`**（会把当次未提交的 failpoint 等改动一起丢掉）；现在已提交，回退用 `git revert <提交>` 或从 `.pre` 恢复。
- 记录：`/mnt/nvme/LLM/0925/EXPERIENCE.md`（`grep -n "^ERR|"` 先看既往错误）、本文件、`fastllm/SSD_CACHE_REWRITE_PLAN.md`（**该文件在主仓且有用户未提交内容，禁止提交/覆盖**）
- 回退锚点：`5e81c371`（提交前）、`af1cd732`（清单修复前）、`32239338`、`fd5d1d05`

## G. 新窗口接手第一步（只读）

1. `git -C /mnt/nvme/LLM/0925/fastllm-ssd-rewrite log --oneline -5 && git status --short && git diff --stat`
2. `grep -n "^ERR|" /mnt/nvme/LLM/0925/EXPERIENCE.md | tail -30`
3. `ps -eo pid,args | grep "[m]ake -j36"`（有输出=正在编译，等它结束）
4. 读完本文件 A–F 后，按"**C. 未完成**"顺序推进：**先补齐提速判据（真 interval4096 + 相邻交错 A/B）→ 处置 (a)(b) → P4 冻结 → §17.2 七行矩阵 → P6 交付**；每一步都要用户对执行本身说"批准"。
