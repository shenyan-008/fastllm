# 任务状态

截至2026-10-01，MTP k=1 + 8K 的 TP5×PP2 正式验收已通过；完整目标仍未完成，详细状态和证据入口见 CURRENT_STATE.md。

## 2026-10-02 追加：权重加载提速（步骤 1a）

- 分支 `feat/qwen38-tp5-pp2-mtp`，HEAD `3842d69e`（在备份点 `ec2aec8f` 之上新增两个提交：
  `f55c485b` 经验记录、`3842d69e` 大块顺序预读特性）。工作区干净，无未提交改动。
- 特性：`include/utils/streaming_bulk_reader.h` 大块顺序预读（`pread` + 每线程 64 MiB 缓冲）
  接入 `src/model.cpp` 的 5 个 `CreateBuffer*` 共 16 处读；开关 `FASTLLM_LOAD_BULK_READ`
  **默认关闭**，关闭时行为与改动前逐字节相同。
- 已验证：编译（SM75/-j36，error 0）、CPU 回归 12/12、真实模型分片逐字节比对一致
  （353,897,472 字节 / 1536 张量，refills=6 hits=1530 fallback_reads=0）。
- **未完成**：实机端到端性能对比数据（首次优化轮因外部 `fastllm5` 进程读同一块 NVMe 而作废）。
  方案、现状、作废原因与重测方法见 `evidence/pp2-load-speedup-20261002/LOAD-SPEEDUP-PLAN.md` §5.1。
- 未入库残留（属已回滚的计时补丁，本次未提交）：`tools/tp5/deploy_tp4_chunk2048_iotiming.sh`、
  `tools/tp5/wait_and_run_iotiming.sh`。

| 工作块 | 当前状态 |
|---|---|
| 独立源码/分支/隔离目录 | 已建立，当前未提交改动只在本副本 |
| 加载提速步骤 1a（大块顺序预读） | 已实现默认关闭并通过正确性验证；**端到端性能待磁盘空闲重测** |
| fastllm6与独立库加载 | 本次实机已使用fastllm6和本目录动态库，maps有证据；不是“待安装” |
| SM75/-j36构建 | 新库已用fastllm6、SM75、--parallel36重编；SHA `62705867…`，ldd来自fastllm6 |
| PLE SSD按行读取 | 128真实shard及字节比对通过，实机PLE_HOST_BYTES=0 |
| 有界加载 | 十卡RSS峰值8.6989GiB、swap0；统一4GiB全链预算仍未完成 |
| TP5合同与CPUembedding | CPU回归通过；不是全部CUDA数值验收 |
| 两阶段权重/前向/直连 | 串行接力已有产品代码；本次warmup首次两组各5rank到23/47层，0→5peer copy有证据 |
| PP2 MTP预热/归一化修正 | C++回归通过；正式k=1实机和API通过 |
| CPU脚本判定 | 14/14通过，包含错误退出0、MTP实际执行和崩溃后不能PASS |
| 正式8K/MTP/API | PASS：短391、长8154输入返回K314159、越界HTTP400；MTP请求期间6次 |
| 真正流水线重叠、取消/提交、k=2/4/8 | 未验收完成 |
| SSD集成/master合并 | 未执行 |

最近正式PASS：`evidence/pp2-implementation-20261001/run-20261001-204855`；第一次失败试跑仍保留在run-20261001-190732，不能混淆。

最近CPU回归：`evidence/pp2-implementation-20261001/warmup-fix/cpu-tests-final.log`（11项）和runner 14项；正式库SHA与PASS摘要见 `final-acceptance-20261001.json`。
