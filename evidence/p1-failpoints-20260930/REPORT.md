# P1 系统调用级故障场景验证报告（ENOSPC=28 / 目录同步失败）

- 日期：2026-09-30
- 验证对象：`fastllm-ssd-rewrite` 的 v4 持久前缀缓存存储（`DiskPrefixV4Store`，纯 CPU）
- 注入方式：现成注入器 `evidence/async-commit-20260930/libinject-io.so`（LD_PRELOAD，只读注入，未改任何产品代码）
- 夹具/脚本目录：`evidence/p1-failpoints-20260930/`
- 主运行日志：`logs/replay-3/`（另有 `logs/20260930-135148/`、`logs/replay-2/`，三者判定逐条一致）

---

## 一、结论（先看这里）

**一句话：三个注入点（数据写 write、数据同步 fdatasync、目录 fsync）都做到了"失败的检查点不发布、不出现半截清单、已提交检查点当场不连坐"；但额外抓到两个真实产品缺陷，都是"一次同步类失败之后、恢复路径被破坏"的问题。**

| 注入点 | 命中证据 | 失败是否可见 | 失败项是否发布 | 已提交项是否连坐 | 判定 |
|---|---|---|---|---|---|
| `write()`=ENOSPC（数据批次写） | `[inject] FAIL write fd=8 seen=1 errno=28` | 是（`v4_control_write`） | 否（`v4_root_missing`） | 否 | **通过** |
| `fdatasync()`=ENOSPC（数据批次同步） | `[inject] FAIL fdatasync fd=8 seen=1 errno=28` | 是（`v4_control_sync`） | 否（开库即读 `v4_root_missing`） | 当场否；**后续恢复路径被破坏→缺陷①** | **缺陷①** |
| `fsync(目录)`=ENOSPC（首次建 control.log 的父目录同步） | `[inject] FAIL fsync fd=9 seen=1 errno=28` | 是（`v4_control_dir_sync`） | 否（live=0） | 当场否；**后续恢复路径被破坏→缺陷①** | **缺陷①** |
| `fsync(目录)`=ENOSPC（首次 Open 建 FORMAT 后同步目录） | `[inject] FAIL fsync fd=3 seen=1 errno=28` | 是（Open 直接失败 `cache_directory_fsync`） | 无半残状态，重开即恢复 | 不适用 | **通过** |
| `fsync(目录)`=ENOSPC（Compact 建 `.tmp` 时同步父目录） | `[inject] FAIL fsync fd=9 seen=1 errno=28` | 是（`v4_control_dir_sync`） | Compact 未生效，旧数据完好 | 否 | **通过** |
| `fsync(目录)`=ENOSPC（Compact rename **之后**同步目录） | `[inject] FAIL fsync fd=8 seen=2 errno=28` | 是（`cache_directory_fsync`） | — | **是：既有检查点全部读不出→缺陷②** | **缺陷②** |
| 对照组（同流程不注入） | 无 `[inject]` 行 | — | — | — | 全部逐字节一致 |

**两个真实产品缺陷**

- **缺陷①：失败提交留下的"孤儿记录"导致序号复用，整份控制日志被判 `CorruptControl`，此后 `RebuildIndex` 永久失败。**
  - 触发：`fdatasync` 失败，或首次建 `control.log` 时父目录 `fsync` 失败（此时记录已完整写入，只是没同步成功）。
  - 机制：`AppendRecordToFile` 的顺序是 `write → fdatasync → （仅首次建文件才）fsync 父目录`（`disk_prefix_format_v4.cpp:740-768`）。失败时记录已经留在 `control.log` 里、序号也已占用，而失败路径把 `impl->sequence` 回退、SQLite 的 `meta('sequence')` 不推进；下一次提交（同进程或新进程都一样）于是复用同一个序号。`ScanControlLog` 要求序号严格递增（`disk_prefix_format_v4.cpp:654`，`header.sequence <= previous → v4_control_sequence`），一旦重复就把**整份日志**判成 `CorruptControl` → 任何 `RebuildIndex()` 都失败（而对象字节其实是好的）。
  - 影响：一次瞬时同步失败后，缓存从"可重建"变成"永久不可重建"；`Open`（catalog 缺失/损坏时会走重建）与 cache 层 `DiskPrefixCache::RebuildIndex()` 都会失败。
  - 对照：`write()` 失败（0 字节落盘，不留记录）**不会**复现，`rebuild ok=1`。
- **缺陷②：`Compact` 在 `rename(.tmp → control.log)` 之后目录 `fsync` 失败，会让**所有既有检查点**读不出来（连坐）。**
  - 机制：`CompactLocked` 先 `fs::rename` 再 `SyncDirectory(root)`（`disk_prefix_cache.cpp:3621-3623`）；抛错被 `catch` 直接 `return false`，**没有**执行 `RebuildIndexBareLocked`。此时内存/SQLite 里的对象 offset 仍指向旧日志，而 `logPath` 已经指向新日志 → 读取到错误字节。
  - 表现：同进程、以及正常重开（`Open` 对已有 catalog 不重建）读 e1/e2 都失败（`v4_object_mismatch`、`v4_object_table_region_bounds`）；必须显式 `RebuildIndex()` 才恢复（实测 `ok=1`）。
  - 对照：`Compact` 在 `.tmp` **第一条记录**处目录 `fsync` 失败时（`skip=0`），旧日志完好、数据全部可读，`ok=0 error=v4_control_dir_sync` —— 这一条是干净的 fail-closed。

**语义边界（不是缺陷，但要记档）**

- S3：ENOSPC 打在 **COMMIT 记录**的 `fdatasync`（`skip=2`）时，提交报失败（`v4_control_sync`），开库即读也确实看不到该检查点；但显式 `RebuildIndex()` 后该检查点**又出现且对象完整**（`objects=2, match=1`）。即"提交报失败"与"本机不崩溃时最终可恢复"不一致；真掉电下不保证，需要更大的故障模型才能定论。

**既有行为（与注入无关，勿误归因）**

- `RebuildIndex`/`Compact` 重建 `roots` 时把 `bytes` 列写成 0（`disk_prefix_cache.cpp:3004`），所以重建/Compact 后 `LiveBytes()=0` → 空间账目失真。**对照组（不注入）同样如此**（`c0-control.log`：重建前 `live_bytes=7680`、重建后 `0`；`c1-control-compact.log`：Compact 后 `0`）。

---

## 二、怎么复现（命令）

```bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/evidence/p1-failpoints-20260930
bash p1-syscall-failpoints.sh            # 默认 RUN_ID=时间戳
# 或指定目录名：RUN_ID=myrun bash p1-syscall-failpoints.sh
```

- 脚本自己编译夹具（用 `build-rewrite/CMakeFiles/disk_prefix_store_test.dir` 里已编译好的产品目标文件链接，**不改 CMakeLists / 不改源码**），
  然后把每个场景的 stdout+stderr 落到 `logs/<RUN_ID>/<场景>.log`，汇总写到 `logs/<RUN_ID>/summary.txt`。
- 所有 case 目录在 `scratch/<RUN_ID>/`（项目内，**不写 /tmp**），每次运行用新目录，不覆盖既有证据。
- 单场景手动跑（例）：

```bash
SHIM=../async-commit-20260930/libinject-io.so
P=./p1-store-failpoint-fixture
C=$(pwd)/scratch/manual; mkdir -p "$C"
$P setup "$C"
env LD_PRELOAD=$SHIM INJECT_FN=fdatasync INJECT_ERRNO=28 INJECT_SKIP=0 INJECT_COUNT=1 \
    INJECT_PATH=control.log $P attack "$C"
$P commit-after "$C"
$P rebuild "$C"                       # → ok=0 error=v4_control_sequence（缺陷①）
python3 p1-dump-control-log.py "$C/cache/v4/control.log"   # 看 seq 重复
```

### 关键原始输出（摘自 `logs/replay-3/`）

注入确实命中（每个注入场景都有一行）：

```
d2-firstlog-dir-fsync.log: [inject] FAIL fsync fd=9 seen=1 errno=28
d5-compact-postrename.log: [inject] FAIL fsync fd=8 seen=2 errno=28
s1-fdatasync.log:          [inject] FAIL fdatasync fd=8 seen=1 errno=28
s2-fdatasync-then-commit.log: [inject] FAIL fdatasync fd=8 seen=1 errno=28
s3-commit-sync.log:        [inject] FAIL fdatasync fd=8 seen=3 errno=28
w1-write.log:              [inject] FAIL write fd=8 seen=1 errno=28
d1-open-dir-fsync.log:     [inject] FAIL fsync fd=3 seen=1 errno=28
d4-compact-tmpdir.log:     [inject] FAIL fsync fd=9 seen=1 errno=28
```

缺陷①（`s2`：fdatasync 失败 → 新进程再提交一笔 → 重建失败）：

```
[p1] attack commit_target_ok=0 seq=0 error=v4_control_sync
[p1] commit_after ok=1 seq=12 error=
[p1] rebuild ok=0 error=v4_control_sequence          <-- 恢复入口坏了
[p1] load name=reopen_e1 ok=1 ... match=1            <-- 旧 catalog 还在，数据暂时读得到
```

同一现象在目录同步失败场景（`d3`）复现：

```
[p1] attack commit_target_ok=0 seq=0 error=v4_control_dir_sync
[p1] commit_after ok=1 seq=4 error=
[p1] rebuild ok=0 error=v4_control_sequence
```

序号重复的直接证据（`p1-dump-control-log.py`）：

```
s2: rec[8] OBJECT_BATCH seq=9 ...   rec[9] OBJECT_BATCH seq=9 ...   <- 孤儿记录与下一笔提交撞号
d3: rec[0] OBJECT_BATCH seq=1 ...   rec[1] OBJECT_BATCH seq=1 ...
```

缺陷②（`d5`：Compact rename 后目录 fsync 失败）：

```
[p1] compact ok=0 error=cache_directory_fsync
[p1] load name=same_process_e1 ok=0 ... error=v4_object_mismatch
[p1] load name=same_process_e2 ok=0 ... error=v4_object_table_region_bounds
[p1] load name=reopen_e1       ok=0 ... error=v4_object_mismatch        <-- 重开也读不出
[p1] rebuild ok=1 error=                                                <-- 显式重建能救回
```

对照：`d4`（Compact `.tmp` 建文件处目录 fsync 失败，`skip=0`）：

```
[p1] compact ok=0 error=v4_control_dir_sync
[p1] load name=same_process_e1 ok=1 ... match=1
[p1] load name=reopen_e1 ok=1 ... match=1
```

---

## 三、对照组（不注入）

| 对照组 | 结果 |
|---|---|
| `c0-control`（setup→attack→verify→重建→再提交） | 目标提交成功；e1/e2/target 全部逐字节一致（`objects=2, match=1`）；重建 `ok=1`；重建后 target 仍一致；还能继续提交读回 |
| `c1-control-compact`（Compact 不注入） | `compact ok=1`；Compact 后与重开后 e1/e2 均逐字节一致 |
| `d1` 的第二次 Open（不注入） | 目录 fsync 失败后重开 `open_ok=1`，随后提交/读回全部正常 |

对照组日志中**没有任何 `[inject]` 行**（`c0-control.log` 里出现的 "inject" 只是阶段名 `rebuild_after_inject`）。

---

## 四、哪些是产品缺陷，哪些是工具/脚本问题

**产品缺陷（真缺陷）**

1. 缺陷①：同步类失败后孤儿记录 → 序号复用 → `RebuildIndex` 永久失败（`s2`、`d3`）。
   定性：**恢复连坐**（失败本身 fail-closed、不投毒；但把"可重建"这条恢复路径永久破坏）。
   建议修法：追加记录失败时**截断/回滚**本条记录（或把已写记录的序号纳入 `impl->sequence`，使下一次提交不复用），
   并让 `ScanControlLog` 对"失败尾部"容忍而非把整份日志判 `CorruptControl`（区分"尾部未提交"与"真损坏"）。
2. 缺陷②：`Compact` rename 之后目录 fsync 失败 → 所有既有检查点不可读（`d5`）。
   定性：**连坐**（一个目录同步失败让全部已提交数据不可用；且正常重开不会自愈）。
   建议修法：`rename` 之后的 `SyncDirectory` 失败时**仍要完成索引重建**（或把该步并入重建的失败边界），
   保证"要么 Compact 完全不生效，要么新日志与索引一致"。

**不是缺陷（已验证 fail-closed）**

- `write()` 失败：不发布、不连坐、之后重建正常。
- `fdatasync` 打在数据批次：当场不发布、不连坐（只要紧跟显式重建，序号被 `RebuildIndex` 推进到最大值，不复用）。
- 目录 fsync 失败在：首次 Open（FORMAT）、首次建 `control.log`（当场）、Compact `.tmp` 建文件处 —— 都是可见失败，且不产生半截检查点。

**工具/脚本问题（不是产品缺陷）**

1. **现成注入器不支持"短写"**：`INJECT_FN=write` 只能让一次 `write()` 整体返回 `-1`，无法制造"写了一半字节落盘"的
   torn record。所以"半截记录"这条 fail-closed 路径本次没覆盖（见第五节）。
2. **验证对象是已编译目标文件，不是当前工作区源码**：仓库里有其他子代理在改源码/重建，`build-rewrite` 里的
   `disk_prefix_cache.cpp.o` 在本次验证期间被并发重建过（mtime 从首次运行的 13:51 变为 13:52:35）。
   我在改动前后各跑一遍（`logs/20260930-135148/` 与 `logs/replay-3/`），66 条判据的判定逐条一致（`diff` 为空），
   说明结论对这次构建差异不敏感；脚本每次运行都会把用到的 `.o` 的 sha256 打进 `summary.txt`（replay-3 用的
   `disk_prefix_cache.cpp.o` = `3383185b…`，也是当前 build-rewrite 里的现状）。
3. 早期一次探索性运行里我把 `verify` 的期望参数写错导致 1 条 `FAIL`（`live_checkpoints` 期望值），已把 `verify` 改成"纯报告 + 脚本判定"，最终脚本无此问题。

---

## 五、未覆盖的点与原因

| 未覆盖 | 原因 |
|---|---|
| 短写 / 部分字节落盘的 torn record | 现成注入器只支持"整次 write 失败"，无法按字节数短写；需要扩展注入器（不在本次"用现成工具"范围内） |
| 真实掉电 / `kill -9` 落在注入之后 | 本次是进程内/进程间重开，没有模拟断电；S3 的"报失败但重建后可见"在掉电下可能不同 |
| 真实磁盘写满（ENOSPC 的背景） | 只是让系统调用返回 `errno=28`，没有真正填满文件系统 |
| cache 层（`DiskPrefixCache`）与真机服务/GPU 路径 | 本次是 store 级 CPU 夹具；未跑真机 runner，也未跑 `disk_prefix_store_test` 全量场景 |
| 驱逐/`ERASE` 在注入下的"可删"语义 | 只验证了"失败的检查点不进 live 集合、不会被当成有效项"；没有对 `ERASE`/FIFO 淘汰路径注入 |
| EIO(5) | 本次按任务要求用 `ENOSPC=28`；EIO 在既有 S3b 真机证据里另有结论 |
| 同一目录下 SQLite 自身 fsync 的精确归属 | 注入器按"路径子串"匹配 fd，`control.log` 与 `catalog.sqlite3` 同目录；本次用"第一个命中的调用 + 产品错误名 + `seen=`"交叉确认，但更细归属属于推断 |

---

## 六、产物与可回退说明

本次**只新增**文件，未修改/删除/移动任何既有证据、缓存、日志，也未改产品源码、测试源码、`CMakeLists.txt`。

| 文件 | sha256 |
|---|---|
| `p1-syscall-failpoints.sh`（可重放主脚本） | `99ac73a2033afa4abadfd33db0a3bba439c79475147874b7270e0da8662aaff1` |
| `p1-store-failpoint-fixture.cpp`（夹具源码） | `a1580747a542ff33c865b3bc17d3dbb6b12045db9aff2b9cc9391e312c89eb3a` |
| `p1-dump-control-log.py`（只读控制日志探测器） | `6b9be21fc0694bf42d18160c9af014f75d83a1c369f5921774c22c8d2ccf7f1f` |
| `libinject-io.so`（复用，未改动） | `e9772fecc2eda07238481b0d7f3ecf518ce3ac87678ec9f6e2234ad5bfb57edb` |

- 验证所用的产品目标文件（`summary.txt` 中也有记录）：
  - `disk_prefix_cache.cpp.o`（replay-3 时）`3383185bad9a3875c725d24a0ca34a4f2c391bd1b9adce37f5c218e8a395a741`
  - `disk_prefix_format_v4.cpp.o` `cc4442a6f11bc850eeac2ef59221bf7618c2594596242725b0bed0b9b19b7580`
- 回退：删除本目录下新增的 `p1-*` 脚本/夹具/`scratch/`/`logs/` 即回到本次任务前状态；产品与既有证据目录未被触碰。
- `EXPERIENCE.md` 仅**追加**了一条 ERR 记录（未改动任何旧行）。
