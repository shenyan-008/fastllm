# 第二批·破坏性场景核查表（2026-10-01）

目的：把"禁止破坏数据"从口头承诺落成"**哪一类已覆盖、证据是什么、哪一类还没覆盖**"的清单。
**本表只做核查与如实标注，不新增代码。**

| # | 场景 | 现状 | 证据 | 还缺什么 |
| --- | --- | --- | --- | --- |
| 1 | **索引库（SQLite）自损坏** | **已覆盖（本轮修好）** | 用例 `sqliteCatalogLossRebuildsFromLog`（`FASTLLM_TEST_ONLY_B7=1` **PASS**）：写坏 catalog → 改名 `*.corrupt-<ts>` 留证 → 照控制日志重建，3 笔数据逐字节可读、`LiveBytes` 正确 | 无（EIO/ENOSPC 不降级已用白名单限定） |
| 2 | **磁盘 EIO / ENOSPC** | **已覆盖（存储层）** | `evidence/closeout-faults-20260930/syscall-run.log`：ENOSPC/EIO 注入 **74/74 PASS**；另有配额 fail-closed 用例 `quotaReservationFailsClosed` | 未在**产品 `.so`** 上直接注入（当时对象是 `disk_prefix_store_test.dir` 的 .o） |
| 3 | **撕裂 / 短写（torn record）** | **已覆盖（存储层）** | `closeout-faults-20260930/SUMMARY.md`：短写 96/96 PASS；半截被 ftruncate 截回、已提交数据不连坐、重建成功 | 同上：未在产品 `.so` 上重放 |
| 4 | **真实掉电** | **不可精确复现；已用 kill -9 近似** | `closeout-p3-20260930/STOP_KILL_REPORT.md`：写入途中 kill -9 → 账本自洽（`live_roots=2`、catalog 一致）、在途 1 笔未误发布、重启恢复到 8192 tokens | **真·断电**（内核页缓存未落盘、文件系统日志回放）无法在本环境模拟；只能声明"未覆盖" |
| 5 | **多进程争用同一目录** | **已覆盖（2026-10-01 补上）** | 新增 `twoProcessesShareRoot`：父进程持 store 提交 3 笔 → 经 `/proc/self/exe` 再起一个自身进程（`FASTLLM_TEST_CHILD_APPEND` 指向同一 root）提交 3 笔 → 父进程再提交 1 笔 → 关闭重开断言 7 笔全在、`RebuildIndex` 成功（跨进程序号若重复必失败）。实测 `make_exit=0`、0 错误、全量 `PASS`、FAIL 行 0。另：同进程双实例 `crossProcessAppendLease` 通过 | 无 |

## 结论

- 与"数据破坏"最直接相关的三类（**索引库损坏、磁盘 EIO/ENOSPC、撕裂/短写**）**已有实测覆盖**，且本轮把
  索引库损坏这一类从"未覆盖"补成了"已覆盖（实跑 PASS）"。
- **仍缺两项**：①真·断电（环境不可模拟）；②真·两个 OS 进程争用同一目录。
- 建议：**②可以在 CPU 侧补**（写一个能 fork 子进程的测试装置，断言 flock 生效、序号不重复、双方重建 ok）；
  **①保持"未覆盖"并如实标注**，不得在交付材料里宣称"任意掉电零破坏"。
