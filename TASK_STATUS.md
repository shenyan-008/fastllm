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

## 2026-10-03 追加：长输出崩溃已修复

- **现象**：请求「写一个贪吃蛇」（贪婪、max_tokens=512）解码到 `contextLen=384` 必崩 `cudaMemcpy2D / cudaErrorInvalidValue`。
- **根因（实测）**：`Qwen4ExpModel::CommitTargetVerificationPrefix` 里对 `candidateIds`/`candidatePositionIds`
  （由主机 `std::vector<float>` 构造）直接用 CUDA 执行器的 `Split` → 源张量无显存数据 → 二维拷贝拿到空指针。
  触发条件为 MTP「部分接受」的提交路径（故无 MTP 的模型不受影响）。
- **曾误判并已被实测否掉**：跨设备复制（上游 `7515b104` / vLLM DeviceGuard 惯例）、KV 扩容几何失步。
- **修复**：切分前按需 `ToDevice(DataDevice::CUDA)`（`src/models/qwen4_exp.cpp`，提交 `8eb81f11`）。
- **验收全过**：贪吃蛇答完 `completion_tokens=512`、短请求仍 `391`、MTP `accepted=1`×6 与 `accepted=0`×1、
  零 CUDA 报错、启动 312,026 ms（加载提速未回退）。
- 新增默认无副作用的诊断打印（提交 `fd60337e`）：2D 拷贝**失败时**打印现场参数与回栈；
  `Data::Expansion` 在 `FASTLLM_2DCOPY_TRACE=1` 时打印扩容几何。建议保留。
- 详细过程与证据：`evidence/pp2-load-speedup-20261002/ROOT-CAUSE-MTP-SPLIT-NULL-SRC.md`

## 2026-10-04 追加：加载进一步优化（未完成，已回退）+ 门禁纪律

- **已达成（已提交，保留）**：① 加载提速 `GetWeightType` 去分配（启动 414→311 秒）；② 长输出崩溃修复（MTP 提交前缀空源指针）。
- **本轮实测分解（TP5 十卡 chunk128，启动约 311~317 秒）**：
  `buffer_total` 106.6 s（读盘 15.0 / 数值转换 0.014 / 申请内存 0.03 / 其它 91.5）；
  `upload` 142.7 s（**TP 切分 99.3 s**：其中给每 rank 分配显存 **60.6 s**、跨卡互访使能 4.0 s、拷贝等 32.9 s；NVFP4 专家重排 38.8 s）。
  切分计数：50,615 次调用 / 379,506 段 / 54.3 GB / 平均每段 143 KB → 有效带宽 548 MB/s（组内聚合实测约 66 GB/s）。
- **60.6 秒分配的直接原因**：`SplitMultiCudaWeight` 对 compact NVFP4 专家传 `directLocalMemory=true` →
  `local.directMemory=true` → `FastllmCudaDirectMalloc`（每次真 cudaMalloc + 全局锁），约 25 万次。
- **失败并已回退**：仅加 `--cuda_slab 225` 无效（被 directMemory 绕过：60.6→63.6 s）；
  进一步"让这些张量走内存池"的改动**把加载弄坏**（日志只有 `load frontier=0 complete` 后退出，原因未查明），
  已 `git checkout HEAD --` 回退并重编（当前库 `d38895a7…`）。
- **纪律强化（因两次违规）**：实机启动**只允许**走自带门禁的脚本
  （`tools/tp5/deploy_pp2_locked.sh`、`tools/tp5/run_slab_experiment.sh`）；脚本内必须"任一卡有显存/利用率/计算进程 → 拒绝启动"，
  且启动前 60 秒复核一次；**禁止内联启动**。违规与教训见 `EXPERIENCE.md`（2026-10-04 两条 ERR）。
