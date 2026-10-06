# T0 实测：`ReadSession::Load` 的成本分解（2026-10-05，用户批准）

> 本文是**实测记录**，不是方案。方案见同目录 `ISSUES-20261005-SSD-HIT-PATH-LATENCY.md`。
> 本文出现的每个数字都来自探针打印或服务/子代理输出；凡属推算的地方都显式标注「推断」。

---

## 0. 为什么要做这次实测（批准来源与依据）

* 用户 2026-10-05 明确要求交付「**确认后的**靠谱方案」，并质问「经验教训看了没有？之前AI踩过的坑？」。
* 复核经验记录成立：`EXPERIENCE.md:419` 写死 **"没有『单步耗时实测』之前不做修复性改动"**，正确做法是 **"贴打卡点，一次量出"**；`EXPERIENCE.md:454`（硬规矩 R1）写死 **"未核对的前提不得写成方案"**；`EXPERIENCE.md:470`（硬规矩 R9）写死 **"任何非只读操作之前必须实际运行 `grep -n '^ERR|' EXPERIENCE.md` 并逐条写明是否适用"**。
* 在此之前我交出的是**带区间的"预计版"方案**，违反上述三条 ⇒ 用户批准做一次 T0 分量实测，用实测替换复算。

**批准范围**（用户原话"批准"）：写只读探针 + 编译 + 跑一次 T0 单步耗时实测（含只读访问项目外 store）；跑完自行收尾。

---

## 1. 方法与安全边界

| 项 | 内容 |
|---|---|
| 探针源码 | `evidence/tools/ssd_load_split_probe.cpp`（新建，**不参与产品构建**） |
| 构建脚本 | `evidence/tools/ssd_load_split_probe.build.sh`（`make -j36`） |
| 探针二进制 | `build-rewrite/t0-load-split/ssd_load_split_probe`（sha256 `106f507dbeb8…`，重编前 `4c66f0ce9ec9…`） |
| 运行日志 | `build-rewrite/t0-load-split/probe2.log`（store 级）、`probe3.log`（完整 ReadSession）、`copy.log`（复制+指纹） |
| 目标检查点 | `key=bbe51e48212c7be4419da3c666150bdbce649f22a29082fafbb17a5054f679d9`，`identity=efeae2631b7e6dd54c4cda59a14632b567783cc913eb610aee2155104066091e`，`length=14336`，`block_count=56` |

**为什么必须用副本**：源码事实 —— `DiskPrefixV4Store::Open` 会 `PrivateDirectory` / 建 `FORMAT` / 打开 SQLite 并跑 `Schema()`，即**会写 `catalog.sqlite3` 的 `-wal`/`-shm`**（`src/utils/disk_prefix_cache.cpp:3886-3935`）。项目外真 store `/mnt/nvme/ssd-prefix-cache-v4-fresh-1` 只获批**只读**，因此先 `cp -a` 17 GB 副本到 `build-rewrite/t0-load-split/store/`，探针只对副本运行。

**项目外真 store 未被改动（前后指纹逐项一致）**：

```
复制前/复制后均为：
  v4/control.log        inode=124780550 size=17515081728 mtime=1791160043
  v4/catalog.sqlite3    inode=124780553 size=2199552     mtime=1791134349
  v4/catalog.sqlite3-wal inode=124780548 size=8322432    mtime=1791160043
  v4/catalog.sqlite3-shm inode=124780549 size=32768      mtime=1791160964
  v4/FORMAT             inode=124780547 size=34          mtime=1791132589
```

**探针只调读接口**：`DiskPrefixV4Store::Open` + `Load` + `DiskPrefixCache::Digest` + `stat` + `/proc/self/io`；**绝不调** `Commit` / `RebuildIndex` / `Compact` / `CancelOldestPending` / `SubmitStaged`。

---

## 2. 三重口径对账（误差 0）

| 口径 | state | block | KV 分片 | 合计 |
|---|---|---|---|---|
| 子代理只读 SQL 复算 | 14,226 | 2,557,678 | 591,114,240 | **593,686,144 B** |
| **探针实测** `object_bytes`（520 个对象） | — | — | — | **593,686,144 B** |
| 生产 `[Prefix SSD] loaded: … read_bytes=` | — | — | **591,114,240** | — |

三者逐字节一致。探针另实测：`objects=520`、`kv_bundles=448`、`blocks=56`、`map_size=520`。

---

## 3. 实测数据

### 3.1 store 级 `Load`（= `DiskPrefixV4Store::LoadWithIdentity`）

| run | 冷/热 | `ms` | `rchar` 增量 (B) | `read_bytes` 增量 (B) |
|---|---|---|---|---|
| A | 冷 | 4461.0 | 3,513,903,717 | 637,497,344 |
| B | 热 | 3903.7 | 3,513,903,713 | 0 |
| C | 热 | 3893.8 | 3,513,903,713 | 0 |
| D | 冷 | 4241.6 | 3,513,903,713 | 637,485,056 |
| E-1 | 冷 | 4229.3 | 3,513,903,713 | 637,485,056 |
| E-2 | 冷 | 3899.0 | 3,513,308,309 | 637,485,056 |

`object_bytes` 每次均为 **593,686,144**，`objects=520`。

`/usr/bin/time -v`（冷跑 A）：最大 RSS **1,178,880 kB**，minor page fault **655,078**，major 0。

### 3.2 完整 `ReadSession::Load`（= 生产 `import-split load_ms` 量的那一段）

| run | 冷/热 | `ms` | `rchar` 增量 (B) | `read_bytes` 增量 (B) | `kv_bundles` |
|---|---|---|---|---|---|
| F1 | 热 | **5606.0** | 3,513,920,096 | 0 | 448 |
| F2 | 冷 | **6038.9** | 3,513,920,096 | 637,485,056 | 448 |
| F3 | 冷 | **5972.1** | 3,513,920,096 | 637,485,056 | 448 |

### 3.3 复刻 `ReadSession::Load:1860` 的重复 SHA + 装载

6 次样本：1525.2 / 1526.3 / 1527.9 / 1517.5 / 1525.1 / 1508.7 ms ⇒ **中位 1525.2 ms**
（对 593,686,144 B ⇒ **371.2 MiB/s**，含 `std::map` 插入与字符串拷贝）

### 3.4 生产对照（同检查点，来自服务自己的日志 `restore-probe-3/server.log`）

```
[import-split] beginread_ms=0.0 load_ms=7939.7 / 8056.3 / 8145.8
[Prefix SSD] import-profile: load_ms=… state_ms=81.1~86.4 kv_ms=517.2~565.5 copy_ms=3.5~3.8 total_ms=8541.5~8801.5
[Prefix SSD] loaded: tokens=14336 … ms=8549.864 read_bytes=591114240 tok_s=1677
```

---

## 4. 实测结论

1. **对象账三重对账一致**：520 个对象 / 593,686,144 B（566.2 MiB）；KV 分片 591,114,240 B 与生产计数器逐字节相同。
2. **5.92× 读放大成立**：`Load` 期间 `rchar` = **3,513,920,096 B = 3351.1 MiB**，对唯一对象 566.2 MiB 是 **5.919×**，对 82 条记录 payload 606.5 MiB 是 **5.526×**。按记录均长 7.52 MB 反推 **467 次记录读取**。
3. **★ 但"重复读盘"不成立（我此前的说法被实测推翻）**：冷跑 `read_bytes` **只有 637,485,056 B = 608.0 MiB**，正好等于那 82 条**不同**记录的 payload。⇒ 那 2743.2 MiB 的重复读**被页缓存吸收，没有重复打盘**。热跑 `read_bytes = 0` 而 `Load` 仍要 3899 ms ⇒ **成本在用户态**：3.35 GB 的 `pread` 拷贝 + 多层 memcpy + 655,078 次缺页。
4. **重复 SHA 那一遍的实测代价 = 1525.2 ms**（占完整 `Load` 的 27%），而不是我此前算术的 1230 ms。
5. **完整 `Load` 的耗时构成**（实测）：
   `5606.0 ms（完整热跑）= 3899.0 ms（store 级）+ 1525.2 ms（重复 SHA+装载）+ 181.8 ms（块链/JSON/kv 重建）`

---

## 5. 缺口归属：子代理 `7a604745` 的生产侧采样结果（已完成）

对**同一检查点**、在项目内副本上跑了一次短探针实机运行（`restore-probe-4`，`load_ms = 7768.1`），以 0.2 s 粒度采服务进程 `/proc/<pid>/io`。

| 量 | 值 |
|---|---|
| 生产 `load_ms`（本次） | **7768.1 ms**（`import-profile` 同一 `tLoad` 变量：`load_ms=7768.1 state_ms=76.7 kv_ms=519.6 copy_ms=3.5 total_ms=8368.0`） |
| `loaded: … read_bytes=` | 591,114,240（= KV 分片，与探针/复算一致） |
| Load 窗口（7.768 s）`rchar` 增量 | **8,315,434,013 B（7.744 GiB）** |
| Load 窗口 `read_bytes` 增量 | **1,298,411,693 B（1.209 GiB）**（相邻采样包围 1.12–1.23 GiB） |
| 孤立探针完整 `ReadSession::Load`（对照） | rchar 3,513,920,096 B；冷跑 read_bytes 637,485,056 B |

**判定（严格按预设判据）**：`read_bytes ≈ 1.30 GB`，既不 ≈3.3 GB 也不 ≈0.6 GB ⇒ **无法判定**。

**但相对证据明确否定 (b)**：若 2743 MiB 重复读真的落盘，`read_bytes` 应 ≈3.3 GB；实测仅为其 **0.39 倍**，窗口内 8.32 GB 的 `read()` 约 **85% 由页缓存满足**。⇒ **(b) 页缓存受压 / 重复读落盘：不成立。**

**(a) CPU 争抢：倾向成立但未证实** —— 实测为 (a) 锚点 0.637 GB 的 2.0 倍，多出的约 0.65 GB 未能归属。

**★ 该窗口的 `rchar`（7.744 GiB）不能当作 `ReadSession::Load` 自身的读数**：它比孤立探针的 3.51 GB 高 **2.37×**，差额来自第 8 节发现的**每请求背景读流**。⇒ **本项目标（干净量出 `Load` 自身字节）未取得**；`ReadSession::Load` 自身字节的权威值仍取孤立探针的 **3.51 GB**。

**缺口重述**：生产 7768.1 ms − 孤立探针完整热跑 5606.0 ms = **2162.1 ms**；结合第 8 节，最可能是**与该背景读流争 CPU/内存带宽**所致（**推断**，未证实）。


---

## 6. 复现命令

```bash
R=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite; D=$R/build-rewrite/t0-load-split
KEY=bbe51e48212c7be4419da3c666150bdbce649f22a29082fafbb17a5054f679d9
ID=efeae2631b7e6dd54c4cda59a14632b567783cc913eb610aee2155104066091e
FAM=f16a0e0d30f7f478e5d4a59fde2f618232a544ca52b8103c1c49127ac80a4507
bash $R/evidence/tools/ssd_load_split_probe.build.sh          # make -j36
$D/ssd_load_split_probe $D/store $KEY $ID 1 cold               # store 级（冷）
$D/ssd_load_split_probe $D/store $KEY $ID 1 warm $FAM         # 完整 ReadSession（热）
```

---

## 7. 未取得

* 生产端 `load_ms` 里那 2450.3 ms 的归属（子代理 `7a604745` 采样中）。
* `filesystem` 为 ext4、无 reflink ⇒ 副本为 17 GB 实拷贝；副本清理需用户批准。
* 本次只测了**一个**检查点（length=14336）。其它长度的成本形态是否同构，未测。

---

## 8. ★ 未预期的重大旁证：每请求 ~0.9 GB/s 的 `read()` 背景流（成因未定位）

**来源**：子代理 `7a604745` 的 `restore-probe-4` 采样；**由我在父会话独立重算 `io-samples.log` 确认**（逐秒增量）。

### 8.1 实测

| 观测 | 数值 |
|---|---|
| 全程 29.2 s（141 个采样点） | `rchar` **+24,945,203,016 B = 23.23 GiB**；`read_bytes` **+2,652,487,680 B = 2.47 GiB** |
| 请求前（t+0、t+1 s） | `rchar = 0 MB/s` ⇒ 该流**不是常驻**，是**请求驱动**的 |
| 请求中（t+2 … t+29 s） | 逐秒 `rchar` 148 → 1106 → 1084 → 1438 → 1464 → 1409 → … → **1940** MB/s（**持续 ~0.9 GB/s**，全程不停） |
| 页缓存命中率 | 约 89%（23.23 GiB 的 `read()` 只有 2.47 GiB 落到块设备） |

### 8.2 关键推论（已验证的观测 + 推断）

* **已验证**：`REQ2` 的 lookup 是 `result=not_needed reason=memory_prefix_available`，**完全没有走 SSD Load**，但仍产生 `rchar` **+10,559,520,085 B（9.83 GiB）**、耗时 10.083 s。⇒ 该流与 SSD 前缀缓存**无关**。
* **已验证**：Load 窗口 `rchar` 7.744 GiB 比孤立探针 3.51 GB 高 **2.37×**；用背景流速率（~0.9 GB/s × 7.77 s ≈ 7.0 GB）加探针值（3.51 GB）与实测相符（数量级吻合）。⇒ Load 窗口读数被污染，**不能**用来量 `Load` 自身。
* **推断（未证实）**：生产 `load_ms` 比孤立探针多的 **2162.1 ms**，最可能是该流与 `Load` **争 CPU/内存带宽**（`Load` 本身是纯 CPU 路径）。这与第 5 节否掉 (b) 一致。
* **推断（未证实）**：该流使每请求多出约 23 GiB 的 `read()` 用户态拷贝 + 2.47 GiB 真实盘读 ⇒ 既是**性能争抢源**，也是**无谓的 I/O 与功耗**。

### 8.3 未定位（不得当结论）

* 该流**是什么**：未取得。已排除"常驻背景流"（请求前为 0）。未排除的候选（**均为猜测，未验证**）：模型权重被反复读、draft 模型相关读、写盘路径的读回校验、`SELFCHECK` 相关读。
* 定它的最短路径（**未执行**）：按 `/proc/<pid>/task/*/io` 分线程采样 + `lsof`/`strace -c -e trace=read,pread64 -p <pid>`，或检查 `/proc/<pid>/fd` 指向。需一次服务实机运行（含 GPU），**需用户批准**。

