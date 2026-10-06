# 修复证据：LiveBytes 记账 + 同根合并保管员（2026-10-01）

本目录是本轮两处产品改动的证据。**只做了 CPU 层验证；真机（GPU）重跑尚未执行。**

## 1. 被验证对象（改前 → 改后）

| 文件 | 改前 SHA256 | 改后 SHA256 |
| --- | --- | --- |
| include/utils/disk_prefix_cache.h | ac0f78e2bb71a82cb14f0b06bdc6601849fc481e45f97fa817639c3ea78f77b4 | 58c6bb23e375e09e1d72a34646ea1e621f50d60890a8819db7c31b9d68bb026c |
| src/utils/disk_prefix_cache.cpp | cfdd9c0cdd8f80443e7627542c1116440c53841eaa9e42a9aba40c7b267cb23b | 94b8c05415e5e9c1e3e16339c9442ca7af19d002dd0a7b153373549cdf492247 |
| test/basic/test_disk_prefix_store_v4.cpp | （**未单独留底**，见 §5） | c119c0d220f72b3f4da654a01e5e1a33c0f3cb65de593b78e9a983336406107c |
| build-rewrite/tools/ftllm/libfastllm_tools.so | ff93f3d4056b370f9f1309bb4e296c422b84e681e6fe326abf2d4df5bb5116b1 | c6650e8ac63d3d5e388a7dc52f6c1aa3c85c78dc95add6889e42440ff5393de6 |

改前三个源文件已复制到 `backup/`（含最终未改动的 `qwen3_5_persistent.inc`）。
改前库指纹、git 状态见 `prechange-lib-sha256.txt`、`prechange-git-status.txt`。

## 2. 两处改动的确切内容

### 2.1 重建/压缩后 `roots.bytes` 不再留 0

旧实现 `RebuildIndexBareLocked` 发布 root 时写死 `upsert.Number(5, 0)`。`LiveBytes()` 是
`SELECT COALESCE(SUM(bytes),0) FROM roots WHERE live=1`，**同时被写路径用于配额/淘汰判断**
（`cache.cpp:3021` 写前拒绝、`:3195` 写后 FIFO 淘汰），因此归零不只是显示错误，而是让
"最多用多少 GB"形同虚设。

改法：扫描结束后新增一段记账回填——按 `sequence` 从旧到新，把每个可达对象**只算给第一个
引用它的 live root**，于是 `SUM(bytes)` 恒等于 live root 可达的唯一对象字节。该口径与写入
路径一致（写入路径 `total` 也只计"本次新写的对象"，只引用条目不计）。

### 2.2 同一个根目录在同一进程只开一个 store

新增 `DiskPrefixV4Store::OpenShared()`：以 canonical `<prefixCacheDir>/v4` 为键做进程内注册
（`weak_ptr`，最后一个持有者析构后自动失效），已存在则复用同一个 actor/SQLite 连接/配额；
配额不一致时 fail closed（`v4_shared_quota_mismatch`）。`DiskPrefixCache::Impl` 的 v4 分支改用
`OpenShared`。**模型层（`qwen3_5_persistent.inc`）未改动**——两个 namespace 构造时自动共用。

## 3. 验证结果

| 项目 | 结果 | 证据 |
| --- | --- | --- |
| 构建 | `make_exit=0`，8 个 Built target，**无 `error:`**，架构 SM75 | `build.log` |
| 新用例（单独跑） | **PASS shared**，exit=0 | `new-tests-after-restore.log` |
| 完整 v4 store 套件 | **PASS disk_prefix_store_v4**，exit=0，0 个 FAIL | `store-full.log` |
| `ctest -R disk_prefix` | **5/6**，唯一失败 `disk_prefix_cache` 的 `packedReadReuse`（base a9020bef 同一断言，基线既有） | `ctest-final.log` |
| **反证（变异测试）** | 把两处修复临时撤掉后新用例 **FAILED shared**，7 条断言失败（含两处 `LiveBytes()==written`、共享同一 store、配额不一致 fail closed） | `red-tests.log` |

新用例 3 个（`test/basic/test_disk_prefix_store_v4.cpp`，可用 `FASTLLM_TEST_ONLY_SHARED=1` 单独跑）：
1. `liveBytesSurvivesRebuildAndCompact`：写入后 `LiveBytes == 对象字节和`；`RebuildIndex` 后仍相等且非 0；`Compact` 后仍相等且非 0；两个检查点仍可读回。
2. `sameRootSharesOneStore`：`OpenShared` 两次返回**同一个指针**；配额不一致 fail closed；两个 identity 各自可写、序号严格递增、重建后仍可读。
3. `cacheNamespacesShareOneStore`：两个 `DiskPrefixCache` 指向同一目录时 `use_count()>=3`（证明确实只有一个 store）；两边都能写、都能读回自己的 key；**读取仍按 identity 隔离**（跨 namespace 读被拒绝）；`RebuildIndex` 后两边数据都还在。

## 4. 尚未验证（不得当作已完成）

- **真机（GPU）重跑**：2048/4096、并发、强杀重启、真实淘汰/压缩后 `LiveBytes` 是否恢复真实、配额是否重新生效——**全部未跑**。
- 多进程场景：注册表是**进程内**的，跨进程仍靠 flock（未改）；未做跨进程重跑。
- 之前所有真机数据（库 `ff93f3d4…`）按纪律**已作废**。

## 5. 过程披露

- `test/basic/test_disk_prefix_store_v4.cpp` 在编辑前**没有单独留底**（该文件本身还带着前几轮未提交的改动）。本轮对其改动是**纯新增**（3 个函数 + `main()` 里 3 行注册 + 1 个 `FASTLLM_TEST_ONLY_SHARED` 分支），未删除或改写既有用例。
- 反证用的变异源码存在 `.scratch-fix-20261001/disk_prefix_cache.cpp.fixed`（修复版），变异版未保留；恢复后用 SHA256 逐字节确认与修复版一致（`94b8c054…`）。

## 6. 回退路径

```
cp evidence/fix-livebytes-merge-20261001/backup/disk_prefix_cache.cpp src/utils/disk_prefix_cache.cpp
cp evidence/fix-livebytes-merge-20261001/backup/disk_prefix_cache.h  include/utils/disk_prefix_cache.h
cd build-rewrite && make -j36 fastllm_tools ...   # 重新编译
```
