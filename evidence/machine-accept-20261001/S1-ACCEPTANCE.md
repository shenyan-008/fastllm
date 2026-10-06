# S1 安全网：实现 + CPU 验收记录（2026-10-02）

分支 `feat/ssd-write-core-v4`；**未 push、master 未动**。

## 提交（可逐条回退）
| 提交 | 内容 |
|---|---|
| `fa4b76f2` | R1/R2：对象批次按记录载荷上限分批写，失败不再残留脏批次 |
| `9d85b21f` | R3 准入票 RAII 归还 + R4/R5/R6（导出状态/钉住预算可配/reason 拆分） |
| `15cc394e` | PruneFinishedHead（非阻塞账目收尾） |
| `640c93aa` | 检查点间隔 2048→256 + d2_submit 重试 + R4 彻底版（请求身份绑定） |
| `06307551` | 背压出队二次扣减守卫（下溢 ⇒ 永久拒写） |
| `e7c9a6ad` | S1-1 撕裂尾截断自愈（一次掉电不再让该 root 永久只读） |
| `f2932827` | S1-2 写入侧对称校验 + S1-3 关停覆盖 store 在途/超时非零退出 + S1-5 D2 暂存默认 256 MiB 可配 |
| `9a3df26f` | S1-4 票租约看门狗（TTL 300s/扫描 30s）+ INV-1 槽位登记前移 |
| `8ef80702` | 测试：4 条 P0 用例 + 2 处旧语义用例改写为"截断自愈" |

## 库
- 冻结候选（修复前）：`65d7791da88fd83e0829eaede55a537cd57c5bbd70410b3d232d84223e0829ee`
- S1 批后：**`f136822efd0c36e2…`**（`make -j36 fastllm_tools` **0 error**）

## CPU 验收（我自己复跑，命令与结果）
```bash
cd /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite
make -j36 disk_prefix_store_test                     # 0 error
TMPDIR=$PWD FASTLLM_TEST_ONLY_P0GUARDS=1 ./disk_prefix_store_test   # exit=0  PASS p0guards
TMPDIR=$PWD ./disk_prefix_store_test                                # exit=0  PASS disk_prefix_store_v4
TMPDIR=$PWD FASTLLM_TEST_ONLY_B7=1 ./disk_prefix_store_test         # exit=0  PASS b7
TMPDIR=$PWD FASTLLM_TEST_ONLY_CANCEL=1 ./disk_prefix_store_test     # exit=0  PASS cancel
TMPDIR=$PWD FASTLLM_TEST_ONLY_SHARED=1 ./disk_prefix_store_test     # exit=0  PASS shared
```
**0 个 FAIL 行**。日志：`evidence/machine-accept-20261001/s1-tests-final.log`、`s1-tests.log`、
`s1-build.log`、`s1b-build.log`、`s1-test-build.log`。

## 新增用例（守住本批修复；修复前必失败 ⇒ 测到点上）
| 用例 | 守什么 |
|---|---|
| `tornTailSelfHealsOnReopen` | S1-1：残尾 → 重开截断到最后一条完整记录、旧数据可读回、**再提交成功** |
| `unfinishedTailPublishesNothing`（改写） | 同上：断言由"垃圾仍在盘上"改为"盘上只剩完整记录" |
| `uncommittedTailBlocksAppend`（改写） | 同上：由"提交必须失败"改为"提交必须成功" |
| `publishedImpliesRestorable` | S1-2：逐笔发布==可读回；恰好 8 MiB 边界可读回；超限**发布前拒绝**（状态 >8MiB / 清单 4097 条 / 通用单对象） |
| `pruneFinishesWithoutRead` | `15cc394e`：只调 `InFlightBytes()`（不做任何读）即自行归零 |
| `backpressureDoubleSubtractGuard` | `06307551`：32 轮"取消队首→背压出队队首"时序，断言无下溢（实测 32/32 命中该时序） |

## 真机实证（触发本批修复的问题）
- r7（间隔 256）：catalog 中 **36 个 kind=4 状态对象 > 8 MiB（最大 16.7 MB）**，
  `server-restart.log` 出现 **15 次** `v4_object_list_bytes`、`lookup: failed=15`
  ⇒ **"发布成功但读不回"**（S1-2 之后将变成**发布前显式拒绝**）。
- r7：`ssd_d2_submit` **8 次**（S1-5 把 D2 暂存从 64 MiB 提到 256 MiB 可配）。
- r1–r6：`host_budget_no_victim` 90 次 → 修复后 **0 次**；`v4_record_payload_bounds` 4 次 → **0 次**；
  durable 75 → 188；磁盘最深检查点 47104 → 77824。

## 未决 / 待办
- **r8**（本批真机验收，库 `f136822e…`）进行中：判据 + 重启命中。
- S2（12 项组织重做）与 S3（9 项）未开始（按"阶段验收通过才推进"）。
- `TOOL-1`：`evidence/tools/ssd_audit_cache_v4.py` 是**过期副本**（不读 catalog），
  权威版在项目根 `测试/ssd_audit_cache_v4.py`；替换需用户批准。
- `VER-1`：`CheckpointJobsLimit` 默认值当前**无功能影响**（只影响一行诊断），决定不改代码。
