> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 三层前缀缓存接手状态（2026-10-10）

本文件是本轮交接的当前入口。10 月 7 日、10 月 9 日文档中的旧 HEAD、旧库与旧验收范围只作历史；用户本轮实时指令优先。目标是完成可运行、可验收的 Qwen3.5 L1 GPU / L2 主机 / L3 SSD 成品，不能将 T0 通过写成三层 GPU 运行验收已完成。

## 1. 位置、授权与状态

- SSH：`ssh sy@192.168.3.10`，本轮已多次成功连接。
- 唯一服务器源码：`/mnt/nvme/LLM/0925/fastllm`。
- 对应本地源码：`E:\Github\LLM\fastllm`。
- 产品源码冻结：`69160d4d3af54d1a3e50aa590a61dbf821caf55e`。
- 本轮回归夹具冻结：`f6dfcd42a677d3e9eb2032cf4276d85eb91a2bec`，父提交为上述产品冻结；只改 `test/basic/test_disk_prefix_store_v4.cpp`，没有改产品源码。
- 交接文档提交另行记录于同步目录的 `sync-result.json`；文档提交不改变产品或二进制。
- 本轮用户已明确允许子代理、实时 SSH 排查与修复，无需重新索要此范围授权。
- 禁止 push、reset、恢复或删除已有 evidence；禁止动模型权重和他人进程；禁止自动重启旧服务。
- 已实现的源码已在服务器；指定目标已构建；指定全量 T0 五项通过；T1 尚未启动；完整 GPU 合同仍未验收。
- 交接时没有遗留 make/ftllm 测试进程；GPU 0–9 最新只读检查均为 0 MiB、0% 且无计算进程。该状态可能变化，新窗口启动前必须重新检查。
- 本轮未启动任何 GPU 服务，未重启旧服务，未跑 147456/256K。

## 2. 必须先读

服务器以下文件均已读取并同步核对，按顺序读取当前版本：

1. `AGENTS.md`
2. `AGENT_HANDOFF.md`
3. `LIMITS.md`
4. `SSD_CACHE_REWRITE_PLAN.md`
5. `docs/prefix-cache-three-tier-contract.md`
6. `docs/prefix-cache-three-tier-handoff-20261009.md`
7. `docs/prefix-cache-three-tier-implementation-plan-20261009.md`
8. `EXPERIENCE.md`
9. 项目根的 `/mnt/nvme/LLM/0925/EXPERIENCE.md`，尤其死点前移、压缩配方与分层测试策略。
10. 本文件和 `docs/prefix-cache-three-tier-next-window-prompt-20261010.md`。

## 3. 已冻结合同

1. L1/L2 互斥：只在真实 L1 回收时迁移到 L2。migration lease、真实 producer CUDA event、D2H 和 host owner 接管完成前，GPU page id 不得交给新请求；失败保留可恢复状态或明确 `capacity_unavailable`。
2. L2 只存 GPU 溢出页；H2D、Record、GPU trie 与 ledger 原子接管成功后删除 host 页；失败保留 L2，清理未接管的 GPU 页与索引。
3. 删除启动/后台 SSD→L2。SSD 请求命中使用临时 buffer 直接恢复到 L1，不登记 L2、不调用 `Qwen35StoreHostKV`。
4. L1/L2 查询无副作用，合并完整连续、身份合法候选，再比较 L3；L2=131072、L3=157696 时采用 L3 157696 并直接进入 L1。压缩 T1 用等价缩小长度验证实际路径，不用该长长度调试。
5. 一本账统一 canonical page identity、NONE/L1/L2/MIGRATING、lease/refcount、CUDA event、reclaim/promotion 和 SSD WRITE_PENDING/DURABLE/FAILED。GPU trie、host pool 和 v4 catalog 必须同步接管/回滚，不能靠 tier 日志代替状态证据。
6. 保留 linear、DFlash/MTP、多模态 span、identity/provenance、v4 校验和恢复边界。SSD 只持久化完整连续、页对齐的输入前缀，不保存生成 token。
7. 先迁移，再安全淘汰 L2；SSD 满时最早安全提交先 FIFO ERASE，再由 Compact 按可达对象回收真实物理空间。不得放松 quota 或通过无限等待掩盖问题。

## 4. 前轮关键产品修复链

```text
69160d4d 调整物理配额预估与淘汰门禁
c3bf7d71 清理提升失败后的页池索引
a9c16ed3 修正物理批次回归夹具
b0fefdf5 完善物理配额门禁与提升失败回滚
55c13a38 修复拒绝发布与导入页引用回滚
44493da4 补齐页账本拒绝后的物理页回滚
8591dcfc 修正v4物理配额失败回收回归
bfcb78a2 修复三层缓存原子接管与回收异常
```

既有修复覆盖 Import 引用异常/复用 L1 转换覆写、跨 manager/layer/KV/TP 的 CommitL1Batch 原子发布、spill 锁序、promotion 回滚、ledger 拒绝后的 GPU trie/页池回滚、capacity_unavailable 禁止无配额 rescue flush、AppendLiveRecord 最后物理门禁、8 MiB 批次预估、无 victim 请求 Compact，以及 hostlimit/RouteB 物理断言。它们仍需 T1 验证真实 producer/DMA/接管路径。

## 5. 本轮 T0 失败与最小修复

验证对象可提前复现：store 物理配额、ERASE 墓碑、Compact 与 FIFO 直接用无 GPU T0，已经这样执行；GPU recycle/promotion/SSD direct restore 用压缩 T1，尚待执行。

- 首轮正式 T0：五项执行完，总退出码 1；store 退出码 1，5 个断言失败：1059、1073、1082、1083、3343。其余四项退出码 0。
- 前四项是 tombstone fixture 只给 `A 的压缩物理大小+512`，A 实际占 16384，ERASE 自己需 4096，因此根本没产生 ERASE，后续腐坏墓碑/重开 fail-closed 断言连锁失败。没有放松产品 quota；将 B 改成 16 KiB、配额改为 A+4096，断言 A+ERASE 能装入且物理不超 quota。
- RouteB 失败 B 后自动 RequestCompact 可在采样前完成，手动 Compact 变成空→空。只在该测试的关键区用已有测试专用 `FASTLLM_DISK_CACHE_DISABLE_BACKGROUND_COMPACT=1` 固定调度，保留严格 `after<before`，不改产品行为。
- fix1 单独 store 退出码 0；随后完整 `final` 出现 FIFO fixture 7 项连锁失败。后台 Compact 抢在 admission 前重写也会改变该用例的物理空间与可回收候选。对 FIFO 用例同样固定后台 Compact 调度，仍调用显式 Compact 并验证严格缩减、共享根/读写保护与新根可读。
- 最终 fix2 单独 store 退出码 0；最终完整 `final2` 五项均为 0。
- 最终 RouteB 实测 `physical_before=126976 physical_after=0 quota=241745`，重试 B、16 块链可达、A 链缺失和重开读回均通过。
- 修复已提交为 f6dfcd42（含接手时已有 FIFO +8192/empty guard 夹具变更，共 28 行增加、8 行删除）；产品源码 SHA 没变。
- 测试专用禁后台变量不能带入 T1 产品进程。

## 6. 构建与二进制绑定

构建目录：`/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit`。

已实查 CMakeCache：

```text
CMAKE_CUDA_ARCHITECTURES:UNINITIALIZED=75
USE_CUDA:BOOL=ON
UNIT_TEST:BOOL=ON
CMAKE_HOME_DIRECTORY:INTERNAL=/mnt/nvme/LLM/0925/fastllm
```

历史实际构建命令（原样保留；后续构建统一使用 `-j30`）：

```bash
make -j36 fastllm_tools prefix_cache_page_ledger_test paged_cache_deferred_recycle_test disk_prefix_store_test disk_prefix_coordinator_contract_test disk_prefix_hostlimit_test
```

实际构建日志均在 `/mnt/nvme/LLM/0925/`：

| 日志 | make 真实退出码 | 范围 |
| --- | --- | --- |
| make-69160d4d-j36.log | 0 | 原冻结版本六目标，error_count=0 |
| make-69160d4d-j36-fix1.log | 0 | fix1 store 测试重编 |
| make-69160d4d-j36-final.log | 0 | fix1 六目标 |
| make-69160d4d-j36-final2.log | 0 | 最终六目标，store 实际重新编译/链接 |

每个日志尾部有 `MAKE_EXIT_CODE=0`。最终产品库没有改动，make 对产品目标是 up-to-date；不能说本轮重新完整编译了全部 CUDA 源码。

最终二进制 SHA256（相对构建目录）：

```text
76745dbc89b82ab37178efb023ebe55716dc42b0fcb7886c4f533ce097774f11  tools/ftllm/libfastllm_tools.so
34787009f01be3063d2a903c0f679e0ac6b4083087245961ab416e20ecd30419  prefix_cache_page_ledger_test
5bb78d9f6ab36069cfb75ef4e42f6ddac59bfc1cfbc06339c58132aeacadb766  paged_cache_deferred_recycle_test
05c79e279bd0725937a967f1f03589bdb3dbd3ce4871d14d37efb78c804ebbb9  disk_prefix_store_test
f7741f84b8d68283341981928e4bd5ff0d226755ceaf43a907ac1eccf37df92a  disk_prefix_coordinator_contract_test
0b8a94cb090971d498bf741d24aad6770f717a8c4cc6f8a8ef70355384e60793  disk_prefix_hostlimit_test
```

最终测试源码 SHA：`44ed190ff6bdcbaa5078796215860db1e3fddc71d51ef7b57fb50b8194e1a035`。

## 7. T0 正式最终结果

最终目录：`/mnt/nvme/LLM/0925/t0-69160d4d/final2`；`TMPDIR/TMP/TEMP` 均设为其 `tmp` 子目录。直接执行二进制，保存 `$?`，没有用 tee/pipeline 代替测试退出码。

| 验证项 | 真实退出码 | 最终日志路径 |
| --- | --- | --- |
| prefix_cache_page_ledger | 0 | /mnt/nvme/LLM/0925/t0-69160d4d/final2/prefix_cache_page_ledger.log |
| paged_cache_deferred_recycle | 0 | /mnt/nvme/LLM/0925/t0-69160d4d/final2/paged_cache_deferred_recycle.log |
| disk_prefix_store | 0 | /mnt/nvme/LLM/0925/t0-69160d4d/final2/disk_prefix_store.log |
| disk_prefix_coordinator_contract | 0 | /mnt/nvme/LLM/0925/t0-69160d4d/final2/disk_prefix_coordinator_contract.log |
| disk_prefix_hostlimit | 0 | /mnt/nvme/LLM/0925/t0-69160d4d/final2/disk_prefix_hostlimit.log |

汇总：`.../final2/t0-summary.txt`，`T0_OVERALL_EXIT_CODE=0`。

失败/诊断历史必须保留：

- 原 `t0-69160d4d/t0-summary.txt`：0/0/1/0/0，overall=1，store 5 项失败。
- `t0-69160d4d/debug-disabled-compact/disk_prefix_store.log`：store=1，诊断全局 env 被前一个 tombstone 用例 unset 后不能隔离 RouteB，仍 5 项失败。
- `t0-69160d4d/fix1/disk_prefix_store.log`：store=0。
- `t0-69160d4d/final/t0-summary.txt`：0/0/1/0/0，overall=1，FIFO 7 项失败。
- `t0-69160d4d/fix2/disk_prefix_store.log`：store=0。

早期误用二进制 `--help` 触发了实际测试，没设置新 TMPDIR，其输出只作诊断、没有可靠单项退出码，不纳入正式 T0。它在源码根留下隔离测试目录，本轮没有清理，也不允许借交接删除。

## 8. T1 接下来怎么继续

T1 状态：未运行，无退出码、无 T1 日志、无完成的 T1 新入口。不能把准备工作说成运行通过。现在可以从压缩 T1 的入口准备继续；若源码/库改变，先重编并重跑 T0。

已只读确认可用：

- 模型 `/mnt/nvme/Qwen/Qwen3.8-27B-FP8`，走本项目 Qwen3.5 实现；草稿 `/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2`。
- Python `/home/sy/miniconda3/envs/fastllm5/bin/python`，已有 ftllm 入口 `/home/sy/miniconda3/envs/fastllm5/bin/ftllm`；fastllm6 也存在，需实查依赖后选择，不安装新依赖。
- 新库的 `PYTHONPATH=/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit/tools`，不得不慎加载旧 build-fastllm-master 库。
- 旧工具 `/mnt/nvme/LLM/0925/测试/ssd_write_acceptance.py` 可复用 `environment/server_cmd/request_body/verify_loaded_library`；`ssd_random_seg_acceptance.py` 原样有 256K 流量、不严格门禁和硬编码 GPU5–9 收尾，不可原样当本轮并行 T1。
- 旧入口模型参数：TP 逻辑 0–3、draft 逻辑 4、fp8_e4m3、DFlash、max_batch=8、gpu_mem_ratio=.96、low_gpu_mem、storage_version=4；调整测试参数必须解释路径/容量依据。

下一步必须执行：

1. 实查同步结果、产品文件 SHA、库 SHA、CMakeCache 和无遗留构建。
2. 再查 GPU 0–4、5–9：每张卡显存、利用率都为 0，计算 PID 为空；任一不满足则等待，不操作他人进程。
3. 新建两组独立 run-dir/cache-dir/TMPDIR/CUDA-cache、端口、日志；建议根目录 `/mnt/nvme/LLM/0925/t1-f6dfcd42`，组目录 `gpu0-4` 与 `gpu5-9`，端口 18140/18141，启动前实查空闲。
4. 用 1–2 分钟压缩输入配置。pin 预算 2–16 MiB、interval=256、host limit 精确缩小的配方来自 EXPERIENCE；保证正常增量能容纳，不能因连一个快照都放不下造成假复现。chunked prefill 与 checkpoint 实际捕获粒度须同时核查。
5. **GPU_PIN_LIMIT_MB 只夹持久化导出 pin，不夹实际 GPU page pool！** 真实 L1 回收由 SetMaxTokens/页池容量控制，不能靠调 pin 就宣称测到 L1→L2。`--kv_cache_limit` 设置的是模型 kvCacheLimit，也须核对是否控制目标 paged pool。不要为了触发回收跑 147456/256K；准备精确的小页池测试入口或用已存在的显式 token-limit API。先拿真实路径证据再跑。
6. 分别取得 L1 回收→L2、L2 H2D/Record/接管后 host 删除、SSD→L1 且 L2 不增长、短 L2 不遮蔽长 L3、producer event/page id 不早复用、失败回滚、输入-only 和关闭排空的可观测证据。仅 tier 文本、cached_tokens 或成功 HTTP 不够。
7. 通过 `/proc/<pid>/maps` 与 SHA 证明真实加载本库；保存每个驱动/服务真实退出码与收尾理由，停止仅自己记录的 PID，确认端口和 GPU 归零。
8. 出现失败回 T0/T1 定位与最小修复，新源码重编/重新绑定 SHA；不要做长跑救场，不重启旧服务。

CPU/store 能验证的部分已提前复现；真实 DMA 所有权与运行时接管不能由这些 T0 替代。还未验证真实 GPU 路径、输出正确性、压缩模型层 HostLimit、durable p50/p95/p99、吞吐/积压、真实进程关闭排空、完整 smoke。不要编造速度数值或称最终成品验收完成。

## 9. 同步与工作区保护

同步目录：`/mnt/nvme/LLM/0925/handoff-three-tier-20261010-f6dfcd42`。

该目录保存 source-manifest.json、source-sync-verification.json、sync-result.json、Git bundle、Git status/index/evidence 前后指纹与构建/T0 元数据。source-manifest 列出本任务全部 17 个源码/构建/回归文件及 8 个合同/限制/交接文件，另加入本次交接文档；按逐文件 SHA 验证。

远端存在旧的 staged/unstaged 混合状态，某些代码显示 MM，index 内容甚至是旧实现。**实际测试对象是工作区文件及其 SHA，不能用 index 或 HEAD 标题代替源码绑定。** 本轮同步保存原 index；不执行 git add -A/commit -a，不把已有 evidence 删除或旧 index 回退一起提交。

同步前 evidence porcelain（NUL 格式）SHA：`3cfd6b48f163e0088429c253933e0694c3ee007ab1db5dd8aab090fc699224dc`。以 sync-result 的前后同值为保留证明。同步可导入本地新增提交对象、将 master 在旧 HEAD 祖先校验后快进，不执行 reset/checkout/rebase/远端 push；原 index 和既有文件删除状态必须保持。

## 10. 每次汇报固定字段

- 验证对象、能否提前复现及依据；
- 产品/回归/文档冻结 commit、工作区额外改动；
- 已实现 / 已静态审查 / 已构建 / 已运行验收的各自范围；
- 构建日志、make 真退出码、实际库路径和 SHA；
- 是否 SSH、是否启动测试服务、是否重启旧服务；
- 每项 T0/T1 真退出码、日志路径、失败终态和收尾状态。

接手后直接推进剩余 T1 与必要修复，不停留在方案，也不要继承旧版本结果为新版本通过。
