# P1「短写 / 半截记录（torn record）」实测报告

日期：2026-09-30　场景脚本：`shortwrite-scenarios.sh`　最终归档运行：`logs-torn/torn-final-r2-20260930/`

---

## 0. 一句话结论

补上了"只写一半（短写 / 半截记录）"的故障注入能力，并实测了产品修复①
（`src/utils/disk_prefix_format_v4.cpp:737-752`，`AppendRecordToFile` 的"失败即 `ftruncate` 截回写前长度"）：

- **修复①在半截记录下确实生效**：写失败后文件被截回写前长度、日志里不留残尾、失败的检查点不发布、
  已提交的检查点不连坐、`RebuildIndex` 成功、后续提交序号不冲突。**S1/S2/S3/S0 全部通过**（详见 §3）。
- **对照组（不注入）逐字节一致、`rebuild` ok**（§4）。
- **额外挖出 2 个产品侧问题**（不是短写工具的问题，§5）：
  1. **S4（既有语义缺陷）**：失败点打在**第 4 条 METADATA 记录**时，`CommitCheckpoint` 报失败，
     但目标检查点其实**已经发布**（能按 key 读到）；SQLite 投影撕裂（`roots` 有它、`checkpoints` 清单没有它）。
     用**现成整写失败注入器**打同一点，行为一模一样 → **与短写无关，是产品在 METADATA 这个点的既有行为**。
  2. **N2（残余风险，需"回滚也失败"的双重故障）**：若 `ftruncate` 本身失败（我人工注入），半截 200 字节
     （含完整 128 字节记录头）会留在 `control.log` 里；之后新提交追加在残尾之后，
     **`RebuildIndex` 永久失败（`v4_control_record_digest`）**。

> 全部结论来自实际运行；无法覆盖/未验证的点见 §7。

---

## 1. 交付物与可重放命令

新增文件（都在 `evidence/p1-failpoints-20260930/`，未改动任何既有证据/产品源码/测试/CMakeLists）：

| 文件 | 作用 | sha256（前 16 位） |
|---|---|---|
| `shortwrite-inject.c` | 短写/半截记录 LD_PRELOAD 注入器源码 | `ef1292eb109baba9` |
| `libinject-shortwrite.so` | 上者编译产物（脚本每次重编，结果一致） | `19e23bcaf47fc71a` |
| `shortwrite-fixture` | 用现成 `p1-store-failpoint-fixture.cpp` + `build-rewrite` 已编译 `.o` 链接出的夹具 | `2bca6c2336f219b8` |
| `shortwrite-scenarios.sh` | 可重放场景脚本（9 个场景、95 条判据） | `afa61fe3323462e3` |
| `shortwrite-dbcheck.py` | 只读检查 SQLite 投影（`roots` vs `checkpoints`） | `1fb52152db9c09e8` |
| `logs-torn/`、`scratch-torn/` | 日志与临时夹具目录（新目录，不覆盖既有 `logs/`、`scratch/`） | — |

**一条可重放命令**：

```bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/evidence/p1-failpoints-20260930 && RUN_ID=my-run bash shortwrite-scenarios.sh
```

（`RUN_ID` 已存在时自动加时间后缀，绝不覆盖；`TMPDIR` 被脚本指到项目内 `scratch-torn/<RUN_ID>/buildtmp`，不写 `/tmp`。）

**被验证的产品二进制**（脚本链接的是 `build-rewrite` 里已编译的 `.o`，**不是**当场从工作区源码重编；
工作区源码当时仍在被其他子代理改动，故记录指纹以便追溯）：

```
69c93544a29222f4b4024cf209db8005d7dfd7bb8ea410137938772a10ab1eb1  .../disk_prefix_store_test.dir/src/utils/disk_prefix_cache.cpp.o
e21b69cf6d1f9e8f9e639437842b56582a13f9397d2fb2f55b4ca6248defa57f  .../disk_prefix_store_test.dir/src/utils/disk_prefix_format_v4.cpp.o
```

---

## 2. 注入器能力（与现成注入器的差别）

现成 `evidence/async-commit-20260930/libinject-io.c` **只能让整次 `write()` 失败（0 字节）**。
新注入器 `shortwrite-inject.c` 拦截路径含 `INJECT_PATH`（默认 `control.log`）的 `write()`，支持：

| 模式 | 环境变量 | 行为 |
|---|---|---|
| 真实短写 | `SHORT_BYTES=K` | 只写前 K 字节并**返回 K**（POSIX 合法短写） |
| 短写后报错 | `SHORT_THEN_ERR=1` | 写进 K 字节后返回 `-1` + `errno`（盘上留下半截记录） |
| 短写后重试也失败 | `SHORT_RETRY_ERR=1` | 第 1 次返回 K，第 2 次（调用方重试剩余字节）返回 `-1` |
| 回滚也失败（反证） | `SHORT_NO_ROLLBACK=1` | 再让 `ftruncate()` 失败 |
| 计数/定位 | `INJECT_SKIP`、`INJECT_COUNT` | 沿用现成注入器风格（第 skip+1 … skip+count 次命中） |

证据行示例（含路径 / 次数 / 请求与实写字节数 / `fstat` 前后文件大小）：

```
[inject-sw] HIT write fd=8 seen=1 idx=1 req=4096 wrote=64 mode=short_then_err pre=36864 post=36928 ret=-1 errno=5
```

`post-pre = wrote` 证明那 K 字节**确实落到了盘上**（不是"假装没写"）。

---

## 3. 场景结果（全部为最终归档运行 `torn-final-r2-20260930` 的实测）

`control.log` 每条检查点提交固定写 4 条记录：`OBJECT_BATCH(seq n) → PREPARE(n+1) → COMMIT(n+2) → METADATA(n+3)`；
setup 两笔后文件 36864 字节（8 条记录）。下面 `skip=0/1/2/3` 分别指第 1/2/3/4 条记录。

| 场景 | 注入点 | 注入命中 | 注入后行为 | 判据结论 |
|---|---|---|---|---|
| **C0** 对照（不注入） | — | 无注入行 | 提交成功、全部逐字节一致、rebuild ok、16 条记录无残尾 | **通过（对照）** |
| **S0** 真实短写 | 第 1 次 write 只写 64B 返回 64 | `wrote=64 mode=short pre=36864 post=36928 ret=64` | 调用方循环重试补齐，提交成功，12 条记录完整 | **通过（合法短写被正确处理）** |
| **S1** 半截 @ OBJECT_BATCH | skip=0，写 64B 后 EIO | `seen=1 ... wrote=64 ... pre=36864 post=36928 ret=-1 errno=5` | 提交失败 `v4_control_write`；文件从 36928 **截回 36864**；8 条记录无残尾；target 读不到；e1/e2 逐字节一致；rebuild ok；`commit-after` ok；再 rebuild ok | **通过** |
| **S2** 半截 @ OBJECT_BATCH（重试也失败） | skip=0 count=2，第 1 次短写 64B，第 2 次 EIO | `seen=1 wrote=64` + `seen=2 req=4032 wrote=0 mode=retry_err ret=-1` | 同上：截回 36864、target 不发布、e1/e2 一致、rebuild ok | **通过** |
| **S3** 半截 @ COMMIT（最危险） | skip=2，写 64B 后 EIO | `seen=3 ... pre=45056 post=45120 ret=-1` | OBJ+PREPARE 完整保留（45056），半截 COMMIT 被截回；target 读不到；e1/e2 一致；rebuild ok；`commit-after` ok（seq=14，序号严格递增）；再 rebuild ok；重开后 live=3 | **通过** |
| **S4** 半截 @ METADATA | skip=3，写 64B 后 EIO | `seen=4 ... pre=49152 post=49216 ret=-1` | 提交报失败；半截 METADATA 被截回；日志 11 条可重建；**但 target 仍可 Load（已发布）**，且 roots/checkpoints 投影撕裂 | **缺陷（既有语义，见 §5.1）** |
| **S4b** 交叉验证（现成整写失败注入器打 METADATA） | `libinject-io.so`，skip=3 整条失败 | `[inject] FAIL write fd=8 seen=4 errno=5` | 与 S4 完全一致：报失败但 target 已发布、投影撕裂 | **缺陷（证明与短写无关）** |
| **N1** 反证：半截 100B + 回滚失败 | skip=0，写 100B 后 EIO + `ftruncate` 失败 | `wrote=100 ...` + `HIT ftruncate ... -> -1` | 半截 100B **留在盘上**（36964）；不足一条记录头，被容忍：target 不发布、e1/e2 一致、rebuild ok | **通过（反证：半截确实留在盘上，回滚是防线）** |
| **N2** 反证：半截 200B（含完整记录头）+ 回滚失败 | skip=0，写 200B 后 EIO + `ftruncate` 失败 | `wrote=200 ...` + `HIT ftruncate ... -> -1` | 半截 200B 留下（37064）；之后新提交报成功并追加在残尾之后；**随后 `RebuildIndex` 失败 `v4_control_record_digest`** | **缺陷（残余风险，见 §5.2）** |

### 3.1 关键原始证据

**注入命中原样行（节选）**

```
[inject-sw] HIT write fd=8 seen=1 idx=1 req=4096 wrote=64 mode=short_then_err pre=36864 post=36928 ret=-1 errno=5
[inject-sw] HIT write fd=8 seen=3 idx=1 req=4096 wrote=64 mode=short_then_err pre=45056 post=45120 ret=-1 errno=5
[inject-sw] HIT write fd=8 seen=4 idx=1 req=4096 wrote=64 mode=short_then_err pre=49152 post=49216 ret=-1 errno=5
```

**S1 注入后（`logs-torn/torn-final-r2-20260930/s1-torn-object.log`）**

```
[p1] attack commit_target_ok=0 seq=0 error=v4_control_write
[p1] stats tag=after-attack live_checkpoints=2 live_bytes=5120
[p1] load name=target ok=0 ... error=v4_root_missing
[p1] rebuild_after_inject ok=1 error=
[p1] commit_after ok=1 seq=12 error=
[p1] rebuild ok=1 error=
```

**S3 半截 COMMIT 后的日志（`dump-s3-torn-commit.txt`）**：10 条记录、`seq` 1..10 严格递增、无尾部残字节；
`target` 读不到、`rebuild_after_inject ok=1`、之后 `commit_after ok=1 seq=14`、`rebuild ok=1`。

**N2 残尾（`dump-n2-norollback-200.txt`）**：

```
rec[8] off=36864 type=OBJECT_BATCH(1) seq=9 payload=3008 physical=4096
# trailing bytes: -3896 (off=40960, size=37064)
```

（探测器按残尾里的**完整记录头**跟进，声明 `physical=4096`，但文件只剩 200 字节 → 越过文件末尾。）

---

## 4. 对照组结果（不注入）

`logs-torn/torn-final-r2-20260930/c0-control.log`：

```
[p1] attack commit_target_ok=1 seq=12 error=
[p1] load name=target ok=1 objects=2 ... match=1
[p1] load name=e1 ok=1 ... match=1
[p1] load name=e2 ok=1 ... match=1
[p1] load name=after ok=1 ... match=1
[p1] rebuild_after_inject ok=1 error=
```

`dump-c0-control.txt`：16 条记录、无尾部残字节。判据：**逐字节一致（`match=1`）+ rebuild ok**。

---

## 5. 发现的产品侧问题（含"是产品还是工具"的判定依据）

### 5.1 S4：失败点在第 4 条 METADATA 记录 → "报失败但已发布" + 投影撕裂【既有语义缺陷】

**实测现象**（`s4-torn-metadata.log`）：

```
[p1] attack commit_target_ok=0 seq=0 error=v4_control_write      ← 报失败
[p1] load name=target ok=1 objects=2 ... match=1                 ← 但能按 key 读到，且逐字节完整
[dbcheck] roots_total=3 roots_live=3 checkpoints=2 target_root_live=1 target_checkpoint=0
```

**代码依据**（工作区当前源码，行号为阅读时行号）：

- `DiskPrefixV4Store::CommitCheckpoint` 先 `CommitBareLocked`（写 OBJECT_BATCH+PREPARE+COMMIT，
  `disk_prefix_cache.cpp:3393`），**COMMIT 记录一落盘就等于发布**（扫描时由 PREPARE+COMMIT 重建 `roots`，
  `:3227-3281`）；随后才追加 METADATA 描述符（`:3401-3404`），失败时只 `--impl->sequence; return false;`（`:3405`），
  **不回滚已发布的 COMMIT**。
- 扫描重建时 `checkpoints` 清单只来自 METADATA 记录（`:3283-3300`），所以 target 出现在 `roots`、不在 `checkpoints`。

**判定 = 产品侧既有语义，不是本工具/脚本问题**：用**现成整写失败注入器**（`libinject-io.so`，非新工具）
打同一点得到完全相同结果（S4b：`commit_target_ok=0`、`target ok=1`、`[dbcheck] ... target_root_live=1 target_checkpoint=0`）。
即"在半截之前 COMMIT 已完整落盘"是事实，注入器只是如实把第 4 条写残。

**影响**：调用方看到"提交失败"会认为数据没落盘（既有代码里会把这笔标 failed 并丢弃），
但该检查点其实可被 `Load` 命中；而 `Checkpoints()` 清单里没有它 → "能命中但不在清单"的撕裂态。

**本次任务判据**：题面要求"半截记录后目标检查点不得发布（无半截清单、读不到）"。
在**发布点及之前**的记录（OBJECT_BATCH / PREPARE / COMMIT）上满足（S1/S2/S3 通过）；
在**发布点之后**的 METADATA 记录上**不满足**——这不是"半截清单"，而是"已完整发布的清单 + 失败的报告"。

### 5.2 N2：回滚（`ftruncate`）本身失败时，残尾会让 `RebuildIndex` 永久失败【残余风险】

**实测**（`n2-norollback-200.log`）：

```
[inject-sw] HIT write fd=8 seen=1 ... wrote=200 ... pre=36864 post=37064 ret=-1 errno=5
[inject-sw] HIT ftruncate fd=8 len=36864 -> -1 errno=5 (SHORT_NO_ROLLBACK)
[p1] attack commit_target_ok=0 seq=0 error=v4_control_write
[Prefix SSD] v4 open: projection was behind the control log; rebuilt.
[p1] commit_after ok=1 seq=12 error=
[p1] rebuild ok=0 error=v4_control_record_digest      ← 此后从零重建永久失败
```

**原因（已由日志直接证明）**：残尾 200 字节里含一条**完整记录头**（声明 `physical=4096`）。
新提交用 `O_APPEND` 追加在残尾之后；从零扫描时按残首那 4096 字节去拼一条记录，摘要不匹配 →
`v4_control_record_digest`。而 `e1/e2` 仍能从既有 SQLite 投影读到（`match=1`），说明**已有数据没坏，坏的是"可重建性"**。

**判定**：这是产品侧残余风险，**但需要"短写 + 回滚也失败"的双重故障**才会出现；
正常单故障（只短写、回滚成功）下不会（S1/S2/S3 全通过）。
`ftruncate` 在真实磁盘上通常不会失败，所以 N2 是"防线被打穿之后"的下限行为，不建议按常态缺陷处理，
但可作为"回滚必须尽力而为且失败要更显眼"的加固依据。

**另注（不是本次缺陷）**：重建后 `live_bytes=0` 在所有场景（含对照组 C0 的 `verify_rebuild`）都出现，
是既有的 `roots.bytes` 写 0 记账问题（`EXPERIENCE.md` ERR-271 已记），与短写无关，本次未展开。

---

## 6. 对照/判定口径

- **"通过"** = 脚本级判据全部满足：注入命中行存在且 `post>pre`、文件截回写前长度、无残尾、
  target 读不到、e1/e2 `match=1`、`RebuildIndex ok=1`、无 `CorruptControl`/`v4_control_sequence`。
- **"缺陷"** = 复现出的产品侧不一致（脚本按 `[finding]` 记录，不计入脚本失败）。
- 最终运行：**95 条检查项，脚本级未通过 0 条，复现产品侧问题 5 条**（S4 2 条 + S4b 2 条 + N2 1 条）。

---

## 7. 未覆盖的点与原因

1. **只有存储层（纯 CPU 夹具）**：没有跑 GPU/服务/runner 全链路，因此
   "请求层遇到 §5.1 的半发布检查点会不会当命中服务"未验证（存储层已证明按 key 能读到）。
2. **只拦截 `control.log`**：`INJECT_PATH` 默认子串 `control.log`；Compact 写的是
   `<root>/v4/control.log.tmp` 等路径（名字不同），本次未覆盖（脚本可传 `INJECT_PATH` 扩展，但未跑）。
   同理未覆盖 `pwrite`/`writev`（产品只用 `write`）。
3. **半截 + 多进程并发（flock 竞争）未覆盖**：所有场景都是单进程顺序调用。
4. **`ftruncate` 失败是人工注入的双重故障**：真实磁盘上少见；N2 是下限行为而非常态。
5. **SQLite 投影文件自身的半截写未注入**：本次只打 `control.log`。
6. **被验证的是 `build-rewrite` 里 18:13/18:30 编译出的 `.o`，不是当场从工作区源码重编**：
   工作区 `disk_prefix_cache.cpp` 等当时仍在被其他子代理改动；若源码变化，需重跑（脚本会把 `.o` sha256 打进 `summary.txt`）。
7. **`live_bytes=0` 记账问题未深挖**：已确认对照组同样出现（既有问题），非本任务范围。
