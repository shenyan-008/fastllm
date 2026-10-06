# B1「清单-only adopt」实测报告（2026-10-05，用户批准）

> **一句话结论**：adopt（父检查点继承）此前把 **566.2 MiB 的 KV 载荷全读一遍、然后原封不动扔掉**
> （成员 `state->inherited` 从赋值到 reset 无任何解引用）。改成只读「状态对象 + 块对象」后，
> **复用请求的 GPU 窗口 4.231 s → 1.973 s（−2.258 s）**，其中**纯空闲 2.515 s → 0.459 s**；
> 而返回给调用方的元数据**逐字符不变**，且**载荷缺失时仍在同一步、用同一个错误码 fail-closed**。

- **最终库 sha256：`ae831140cd88f3dbc6f02d7351200a51ba96be07a05f64fe3bc9239ceae9a004`**
- 无「存在性校验」的中间库：`fa6c3952f0f984f4c37abd4b944c6e7eebcee7b282d0dab8e0518c0b4ea4bc82`（用于证明校验代价 ≈0）
- 对照库（A1+A2+A3）：`52ae6b18ea256fa5ae59308a3d93453ebae5c0076a615987ba90b0527ae4c2d3`
- 改动前 git head：`9caa3667`（基线 `BASELINE OK`）
- 探针 sha256：`509979b1f5a59d66fc14949bec2e73beb6ba9d54f0be15ab42e0cd7f0a4fdab1`

---

## 1. 病灶（实现层，逐行证据）

`src/models/qwen3_5_persistent.inc:1581-1607` 的 `adoptFrom`：

```cpp
auto inherited = std::make_unique<DiskPrefixCache::ReadSession>(store->BeginRead());
const auto parent = inherited->LoadManifest(key);   // ← 改后；改前是 inherited->Load(key)
...
state->kv = parent["kv"].array_items();             // 只用它的 JSON 元数据
state->issued = expectedLength;
state->inherited = std::move(inherited);            // ← 存起来，然后再也没被用过
```

**「从没被用过」的取证（全仓 grep，不是转述）**：`inherited` 在 `src/ include/ tools/ test/` 里共 9 处 ——
`:252` 成员声明、`:1584/:1594` 是**局部**变量（构造 + 取数）、`:1595-1597` 是另一个叫 `inheritedBytes` 的局部量、
`:1607` 赋值、`:2046` 与 `:2570` 各一次 `reset()`。
⇒ **`state->inherited` 这个成员，从被赋值到被销毁，中间一次解引用都没有。**

而 `ReadSession::Load`（`src/utils/disk_prefix_cache.cpp:1851-1927`）为了返回那份 JSON，做了：
- `:1875` 把**全部 520 个对象**（实测 593,686,144 B = 566.2 MiB）读进内存；
- `:1913` 真正要用的 `state["kv"]` 其实是由 **56 个块对象**里的 bundle 拼出来的；
- 那 566 MB 的 KV 分片是 `chunk` 引用指向的**载荷**，只有 `ReadMany` 会取；
  **adopt 从不调用 `ReadMany`**。

⇒ 463 个载荷对象（520 − 1 个状态对象 − 56 个块对象）**读了就扔**。

**实测代价**：`adopt_begin t_ms=0.2 → adopt_done t_ms=2975.1` = **阻塞 2974.9 ms**，
且它在**请求路径上**（调度线程卡在导出路径里）⇒ GPU 空转。

---

## 2. 改动（4 个文件，均为「只加新路、旧签名语义不变」）

| 文件 | 位置 | 内容 |
|---|---|---|
| `include/utils/disk_prefix_cache.h` | `:73` | 新增私有 `ReadSession::LoadInternal(key, sourceIdentity, manifestOnly)` |
| `include/utils/disk_prefix_cache.h` | `:98` | 新增公开 `ReadSession::LoadManifest(key, sourceIdentity="")`（含完整理由与证据注释） |
| `include/utils/disk_prefix_cache.h` | `:234` / `:387` | `DiskPrefixV4Store::Load(..., error, bool manifestOnly=false)`、私有 `LoadWithIdentity(..., bool manifestOnly=false)` |
| `src/utils/disk_prefix_cache.cpp` | `:1473` | `ReadSession::State` 加 `bool manifestOnly`（会话口径标记） |
| `src/utils/disk_prefix_cache.cpp` | `:1851-1857` | `Load` / `LoadManifest` 拆成 `LoadInternal` 的两个薄包装 |
| `src/utils/disk_prefix_cache.cpp` | `:1875` | v4 分支把 `manifestOnly` 透传下去 |
| `src/utils/disk_prefix_cache.cpp` | `:1950` | **`ReadMany` 守卫**：清单-only 会话取字节 ⇒ 当场 `manifest_only_read_requires_full_load` |
| `src/utils/disk_prefix_cache.cpp` | `:4748-4762` | 新增 `requireObject`：清单-only 下**只验存在、不取字节**，同款 2000 ms 有界重试 |
| `src/utils/disk_prefix_cache.cpp` | `:4771` / `:4805` | **两处跳过载荷字节取回**（①状态对象分片 ②块引用的 KV 分片＝566.2 MiB 大头） |
| `src/models/qwen3_5_persistent.inc` | `:1594` | adopt 改调 `LoadManifest` |

**旧签名全部保留**（`manifestOnly` 是**默认 false 的尾参**）⇒ 既有 75 处调用方零改动；
`ReadSession::Load`（Import / 多模态编码器读路径）走全量，**一行没动**。

### 2.1 为什么安全（这是本项最容易被做错的地方）

清单-only 少了 566 MB 的**字节**，但**「父分片可读」的 fail-closed 证明不能推迟到提交侧**：
提交侧的批量 `HasObject` 发生在**写 worker 的 `Commit` 里**，失败表现为 `write_skipped: v4_object_missing`
⇒ **那一笔检查点丢点**；而改动前的语义是 adopt **当场失败** ⇒ 走回退/整段重导 ⇒ **不丢点**
（这正是 2026-09-30 P0 一轮修出来的性质，见 `EXPERIENCE.md` 的 ERR:242 / ERR:247）。

⇒ 因此**在 adopt 这一步就补了 `requireObject` 存在性校验**（有界重试同款：先 `DrainForRead`、
最多 2000 ms、绝不无限等），把错误发生点与错误码**保持在原位**。

**负例注入实测**（见 §5）：把 store 副本里 `objects` 表**全部 kind=1（载荷）对象删掉**后，
- 清单-only：`[Prefix SSD] v4 object missing (manifest-only): hash=076902413eb4f445…` → `EXCEPTION v4_block_chunk_missing`
- 全量：`[Prefix SSD] v4 object unreadable: hash=076902413eb4f445… error=v4_object_missing` → `EXCEPTION v4_block_chunk_missing`

**同一个 hash、同一个错误码、同一步骤失败** ⇒ 发生点未推迟。

---

## 3. 证据一：T0 探针 A/B（无 GPU，秒级，正确性硬判据）

同一 store 副本、同一 `key/identity`（`bbe51e48…` / `efeae2631b…`，检查点 length=14336）。

| 口径 | plain（全量） | manifest（清单-only） | 变化 |
|---|---|---|---|
| store 级 **冷** | 2575.7 ms；520 对象；593,686,144 B；rchar 645,528,296 | **284.0 ms**；**57 对象**；2,571,904 B；rchar 52,909,811 | **−89.0%**；−463 对象；rchar −91.8% |
| store 级 **热** | 2584.9 ms；520 对象；rchar 645,528,289 | **242.7 ms**；57 对象；rchar 52,909,811 | **−90.6%** |
| 完整 `ReadSession` **冷**（最终库） | 2864.9 ms；rchar 645,544,674 | **491.3 ms**；rchar 52,909,811 | **−82.9%** |
| 完整 `ReadSession` **热** | 2317.2 ms | **437.4 ms** | **−81.1%** |

**正确性（4 条硬判据全过）**
1. **plain 路径零变化**：store 级顺序敏感集合指纹（冷）=
   `8a1faa0acde9dfb2eba1281ae4a17d819bf17f487f3fa2dc754d8c3745e9b411`
   —— 与 A1/A2/A3 基线**逐字符相同**。
2. **manifest 的 hash 序列是 plain 序列的子序列** = 1（顺序不变、只少了载荷）。
3. **完整 `ReadSession` 返回的 `state.dump()` 指纹：plain 与 manifest 逐字符相同**
   = `73cb4b86ff54fb930ccf0dffa2c2bcbfe1b3dc3a184ff4e171cacb33ab542bb1`。
4. 两口径的 `kv_bundles=448 / chunk_refs=448 / blocks=56` 相同；`hash_mismatches=0`。

> 判据 3 是关键：**清单-only 只是少取字节，交给调用方的元数据一个字节都没变**。

原始日志：`B1-RAW-20261005/b1-store-both.log`、`b1-full-both.log`、`b1-warm-both.log`、`b1b-verify.log`。

---

## 4. 证据二：T1 真机 A/B（压缩短跑，一次 2 条同前缀 16K 请求）

三次运行**只有库不同**：同一 store 副本、同一 `start.sh` 启动行、同一 `request-body.json`（`cmp` 一致）、
同样不设 `FASTLLM_PREFIX_CACHE_SELFCHECK`（=A5）、0.5 s 粒度采 `nvidia-smi` + `/proc/<pid>/io`。

| 指标 | 旧库 `52ae6b18` | 中间 `fa6c3952` | **最终 `ae831140`** |
|---|---|---|---|
| **`adopt_begin`→`adopt_done`** | 2974.9 ms | 651.2 ms | **668.8 ms（−77.5%）** |
| **REQ2 GPU 窗口**（请求→首个 `[Prompt]`） | 4.231 s | 1.886 s | **1.973 s（−2.258 s，−53.4%）** |
| **REQ2 纯空闲**（全卡 ≤1%） | 2.515 s | 0.000 s | **0.459 s（−2.056 s）** |
| REQ2 窗口 `rchar` | 614.8 MiB | 50.5 MiB | **50.5 MiB（−91.8%）** |
| REQ2 窗口 `read_bytes` | 0 | 0 | 0（页缓存热） |
| **REQ1 GPU 窗口**（SSD 冷命中） | 5.757 s | 6.151 s | **5.747 s（不变）** |
| REQ1 纯空闲 | 3.951 s | 3.446 s | **3.940 s（不变）** |
| REQ1 `import-profile load_ms` | 3580.7 | 3685.6 | 3673.4 |

**因果闭合**：窗口降低 2.258 s ≈ adopt 段降低 2.306 s，**差 48 ms**。
字节侧三方一致：生产窗口 `rchar` 50.5 MiB ≈ T0 manifest 冷跑 52,909,811 B ≈ 理论（状态+块对象）。

**复现性**：最终件与中间件（差别只是多了一轮存在性校验）**各自独立跑一次**，adopt = 668.8 / 651.2 ms、
REQ2 窗口 = 1.973 / 1.886 s ⇒ 复现；且**存在性校验的代价 ≈ 0（差 17.6 ms，落在噪声内）**。

**REQ1 为什么没变（如实）**：REQ1 走的是**SSD 冷命中的 Import 路径**，它**必须**把 566 MB 载荷读进来
（要拷进 GPU 页），B1 不可能也不应该省它。它的约 3.9 s 空闲**原样存在**。
中间那轮 REQ1 的 6.151 s 是**运行间波动**——最终件回到 5.747 s（baseline 5.757 s），
且三轮的 REQ1 `rchar` 完全相同（646,202,696 B）。

原始日志：`B1-RAW-20261005/b1b-*.log`（最终件）与 `samples.log / timeline.log / client-marks.log`（中间件）、
`t1-a1a2a3-*.log`（旧库）。

---

## 5. 证据三：负例注入（载荷缺失必须 fail-closed）

做法（**不碰真 store**）：把项目内副本的 `catalog.sqlite3`(+`-wal`/`-shm`) 复制到 `store-nochunk/`，
`control.log` 用**硬链接**（不产生 17 GB 拷贝），然后
`DELETE FROM objects WHERE kind=1;`（删掉全部 7291 个载荷对象，保留 93 个状态对象与 738 个块对象）。

| 口径 | 结果 |
|---|---|
| 清单-only | `v4 object missing (manifest-only): hash=076902413eb4f445…` → `EXCEPTION v4_block_chunk_missing`（rc=1） |
| 全量 | `v4 object unreadable: hash=076902413eb4f445… error=v4_object_missing` → `EXCEPTION v4_block_chunk_missing`（rc=1） |

⇒ **fail-closed 的发生点与错误码都被保住了**，不会退化成"adopt 静默成功、检查点后来丢点"。

---

## 6. 判据（全部来自实测）

| 编号 | 判据 | 结果 |
|---|---|---|
| B1-1 | 清单-only 返回的 `state` 与全量**逐字符相同** | **PASS**（`73cb4b86…`） |
| B1-2 | plain 路径零变化（指纹 + 耗时 + 三轮 rchar 相同） | **PASS** |
| B1-3 | `adopt_begin→adopt_done` ≤ 800 ms | **PASS**（668.8 ms） |
| B1-4 | 复用请求 GPU 窗口 ≤ 2.0 s | **PASS**（1.973 s） |
| B1-5 | 复用请求纯空闲 ≤ 0.5 s | **PASS**（0.459 s） |
| B1-6 | 载荷缺失时 adopt 必须当场 fail-closed（发生点不推迟） | **PASS**（§5 注入实测） |
| B1-7 | 清单-only 会话误调 `ReadMany` 必须 fail-closed | **PASS（代码守卫，未注入）**：`:1950 manifest_only_read_requires_full_load` |
| B1-8 | CPU 单测无新增红 | **PASS**（§7） |

### 与方案原预测的差异（如实）
`PLAN…md:199` 原预测「内存命中路径 7370.4 → **≤0.45 s**（A1 后 ≤0.05 s）」。
**实测最终 0.6688 s，比 ≤0.45 s 的预测差 0.22 s**，比"A1 后 ≤0.05 s"的乐观估计差更多。
原因是剩余的 0.65 s 不只是"取 57 个对象"：还有 `ChainBlocks` 56 次点查、
448 个 bundle 的 JSON 解析与拼装、以及有界重试逻辑本身。**预测偏乐观，以实测为准。**

---

## 7. 编译与单测

- 构建：`build-rewrite/`，`cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..` + `make -j36`，
  日志 `BUILD-B1-20261005.log`（首次）与 `BUILD-B1b-20261005.log`（加守卫后）：两轮 **`error:` 0 条**，
  7 个 target 全部 `Built target`（`fastllm_tools` + 6 个 CPU 测试）。
- 单测日志：`CPUTEST-B1-20261005.log` / `CPUTEST-B1-cache-20261005.log`
  - `disk_prefix_store_test` → `PASS disk_prefix_store_v4`（含 `test/basic/test_disk_prefix_store_v4.cpp:1580 referenceOnlyObjectsAppearInListing`，`:1625-1630` 断言"引用不存在的对象 ⇒ `v4_object_missing`"）
  - `disk_prefix_format_test` → `PASS`；`disk_prefix_hostlimit_test` → `PASS`
  - `disk_prefix_storage_test` → `PASS`；`disk_prefix_coordinator_contract_test` → `PASS`
  - `disk_prefix_cache_test` → 仍在 `test/basic/test_disk_prefix_cache.cpp:292 packedReadReuse` abort
    —— **既有失败**，与 `evidence/closeout-p3-20260930/ctest-after-fix.log:136` 同一条断言同一行，与本次改动无关。

---

## 8. 回退

```
git restore --source=9caa3667 -- \
  include/utils/disk_prefix_cache.h src/utils/disk_prefix_cache.cpp src/models/qwen3_5_persistent.inc
```
B1 只**新增**一条路径、旧签名与旧调用方全部保留；`manifestOnly` 默认 false ⇒ 回退只需把
`.inc:1594` 的 `LoadManifest` 改回 `Load` 即可（等价于一键失效），无需改接口。

---

## 9. 未取得 / 残余风险（如实）

1. **只测了一个检查点**（length=14336）。其它长度的成本形态是否同构未测；但机制与长度无关
   （载荷占 463/520 个对象，任何长度都成立）。
2. **没有常驻回归测试**：B1 的正确性只能靠 T0 探针 A/B（探针不进产品构建）＋ §5 的负例注入复验。
   负例注入用的 `store-nochunk/` 是**手工搭的临时夹具**（不是测试用例），**无法在 CI 里自动重跑**。
   这是本项**仅存的最大缺口**。
3. **对照组是历史值**：旧库的 T1 数据取自 `t1-verify-a1a2a3`（同一 store 副本、同一启动行、同一请求体）。
   该 store 每轮收尾被服务追加 380,928 B（占 control.log 17,516,605,440 B 的 **0.002%**），
   **未做"同日把旧库重编回来再跑一次"的严格 A/B**。不过 REQ1 三轮 rchar 逐字节相同、
   且 T0 已证 plain 路径指纹与耗时均未变，可判为该差异可忽略。
4. **REQ1（SSD 冷命中）的约 3.9 s 空闲 B1 完全没动** —— 那是 Import 必须付的读盘成本
   （566 MB，实测 158–165 MB/s 有效带宽，远未吃满设备）。
   要消它只能靠「把读挪出请求路径 / 与别的请求重叠」，与本项无关。
5. `requireObject` 走的是**单条** `HasObject`（463 次 prepare+query）。提交侧同规模用**批量 500/次**
   是 20–35 ms 级；本项 463 次没有单独计时，推测同量级（T0 manifest 冷跑 491.3 ms 里占比很小）。
   未单独度量。

---

## 10. 复现命令

```bash
R=/mnt/nvme/LLM/0925/fastllm-ssd-rewrite; D=$R/build-rewrite/t0-load-split
KEY=bbe51e48212c7be4419da3c666150bdbce649f22a29082fafbb17a5054f679d9
ID=efeae2631b7e6dd54c4cda59a14632b567783cc913eb610aee2155104066091e
FAM=f16a0e0d30f7f478e5d4a59fde2f618232a544ca52b8103c1c49127ac80a4507

bash $R/evidence/tools/ssd_load_split_probe.build.sh                        # make -j36
$D/ssd_load_split_probe $D/store $KEY $ID 1 cold ""   both                 # store 级 A/B
$D/ssd_load_split_probe $D/store $KEY $ID 1 cold $FAM both                 # 完整 ReadSession A/B（正确性硬判据）
$D/ssd_load_split_probe $D/store-nochunk $KEY $ID 1 warm $FAM manifest     # 负例：必须 EXCEPTION v4_block_chunk_missing

bash $R/build-rewrite/ssd-throughput-v4/t1-verify-b1b-20261005/run-probe.sh # T1 真机（约 2.5 分钟，跑完自动收尾）
```
