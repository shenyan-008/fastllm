# 任务状态

截至2026-10-01，MTP k=1 + 8K 的 TP5×PP2 正式验收已通过；完整目标仍未完成，详细状态和证据入口见 CURRENT_STATE.md。

## 2026-10-02 追加：权重加载提速尝试（**已回退，未采用**）

- 分支 `feat/qwen38-tp5-pp2-mtp`，HEAD `68eef66d`。"大块顺序预读"（提交 `3842d69e`）
  **已在 `68eef66d` 用 git revert 完整回退**：`src/model.cpp`、`CMakeLists.txt` 及该特性新增的 3 个文件
  全部回到备份点 `ec2aec8f` 的状态；重编后动态库 SHA256 前 16 位回到 `6a0f3d458a37d0ea`（与最初干净库一致）；
  CPU 回归 11/11 通过、CTest 回到 150 项。
- **回退原因（实测）**：默认关闭时基线正常——TP5 十卡 chunk128、冷缓存下
  `weights_prepare` 94,101 ms、`weights_load` 103,743 ms、`ready` 414,020 ms（≈6.9 分钟）、短请求返回 391；
  但**打开后严重变慢**：同一配置 16.1 分钟 `weights_load` 才到 33%（约慢十几倍），当场终止。
  判定为负优化，不予采用。
- 保留的产物：经验记录（`f55c485b`）与方案/实测档案 `evidence/pp2-load-speedup-20261002/LOAD-SPEEDUP-PLAN.md`
  （含设计来源、离线实测、失败数据与作废说明）。**代码里不保留该特性。**
- 未入库残留（属更早已回滚的计时补丁，未提交）：`tools/tp5/deploy_tp4_chunk2048_iotiming.sh`、
  `tools/tp5/wait_and_run_iotiming.sh`。


| 工作块 | 当前状态 |
|---|---|
| 独立源码/分支/隔离目录 | 已建立，当前未提交改动只在本副本 |
| 加载提速步骤 1a（大块顺序预读） | **实测为负优化，已完整回退**；加载性能维持基线（启动约 6.9 分钟） |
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
