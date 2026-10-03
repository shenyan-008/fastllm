# 任务状态

截至2026-10-01，MTP k=1 + 8K 的 TP5×PP2 正式验收已通过；完整目标仍未完成，详细状态和证据入口见 CURRENT_STATE.md。

## 2026-10-03 加载提速（**已达成并提交**）

- 分支 `feat/qwen38-tp5-pp2-mtp`，HEAD `a5be662c`（工作区干净）。
- 已提交：`e25936a1` 分段计时（默认关闭，`FASTLLM_LOAD_TIMING`）+ 实测分解 + 第二轮调研；
  `a5be662c` **GetWeightType 通配匹配去分配**（本次提速）。
- 实测分解（TP5 十卡 chunk128，改前 ready 398 s）：`GetTensorMap` 84.1 s ｜ 主加载 297.8 s
  （上传 142.9 s、CreateBuffer 内 CPU 变换 91.0 s、**读盘仅 15.3 s**）｜ warmup 7 s。
- 优化结果：`tensorMap` 86,266 ms → **3,000 ms**；**ready 398,053 ms → 310,697 ms（−87.4 s，−22%）**；
  对照最初干净基线 414,020 ms 为 **−103.3 s（−25%）**；短请求仍 `391`；CPU 回归 11/11。
- 等价性：离线用全部 149,019 个真实名字比对新旧匹配实现，**0 处不一致**。
- 剩余大头（下一步候选）：上传显卡 140.3 s、CPU 换格式 93.2 s。
- 已否掉的方案（勿再试）：合并磁盘小读（实测负优化，已回退，见 `8b0840a2`）。
- 详情：`evidence/pp2-load-speedup-20261002/MEASURED-BREAKDOWN.md`。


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
