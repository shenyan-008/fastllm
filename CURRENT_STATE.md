# TP5 × PP2 × MTP：当前状态

更新：2026-10-01（2026-10-02 追加加载提速进度，见下节）。MTP k=1 + 8K 的 TP5×PP2 正式验收已通过；k=2/4/8、取消、真正多请求流水线、统一预算和SSD集成仍未完成。代码、编译与实机结果必须分别看待。

## 2026-10-03 加载提速（**已达成并提交**）

- 当前 HEAD `a5be662c`（分支 `feat/qwen38-tp5-pp2-mtp`；基线 `bb1d41f5`，快照 `ec2aec8f`），工作区干净。
- 启动时间：**414 s（最初干净基线）→ 310.7 s**，省 **103 s（−25%）**；
  改动为 `src/fastllm.cpp` 的 `WeightMap::GetWeightType` 去掉每条模式的二维表分配
  （离线对全部 149,019 个真实名字验证新旧结果 0 处不一致）。
- 实测分解与全过程：`evidence/pp2-load-speedup-20261002/MEASURED-BREAKDOWN.md`；
  第二轮调研（按症状找业界证据）：同目录 `RESEARCH-ROUND2-SYMPTOM-MATCH.md`。
- 剩余大头：上传显卡 140.3 s、CPU 换格式 93.2 s（读盘仅 15.3 s，非瓶颈）。
- 分段计时保留但默认关闭（`FASTLLM_LOAD_TIMING=1` 才开），不影响正常启动。


## 固定目标与隔离

- 唯一改动副本：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2`；分支 `feat/qwen38-tp5-pp2-mtp`；基线提交 `bb1d41f5149f3e772ddd1c2b06ad7b942e144114`；最新提交见上节。
- 原始模型 `/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4` 只读；原仓、SSD 副本、master、其他项目和他人进程不修改。
- GPU0–4：TP5，目标层0–23和PLE；GPU5–9：TP5，目标层24–47、输出头和MTP。
- MTP 必开且须有实际草稿/验证证据；先 k=1、严格贪婪、输入与输出合计8192，后续 k=2/4/8。
- PLE 的128个shard留在SSD按行读取；共享BF16 token embedding由一个CPU所有者持有。CPU查词/SSD读行不作为GPU之间的中转通道。
- GPU间数据禁止CPU内存中转，允许PCIe主桥。所需卡有外部计算进程、任何非零显存或非零利用率就等待；查询失败为UNKNOWN。
- fastllm6、独立SM75构建、`--parallel 36`、项目内TMPDIR。CPU>50%、其他构建或外部性能测试竞争时不启动重构建。
- 用户已授权方案/goal/计划内修改、编译与实测无需逐项批准；master合并及破坏性历史处置不自动执行。

## 已验证

| 项目 | 结果与证据 |
|---|---|
| PLE真实SSD数据 | `evidence/ple-ssd-20261001/real-ple-all-shards-3.log`：128 shard，PLE_HOST_BYTES=0，51,200,245,760 bytes；首/中/末行逐字节一致 |
| TP5组内P2P探针 | `evidence/ple-ssd-20261001/tp5-p2p-probe.log`：GPU5–9的20个有向GPU读取及NCCL求和/广播通过；不代替另一组或所有跨组验收 |
| CPU回归 | `evidence/pp2-implementation-20261001/cpu-review/cpu-tests.log`：9/9通过，包括TP5布局、共享embedding、MTP候选存储、Stage0交接出口和Stage1拒绝回退 |
| 候选张量生命周期 | `cpu-review/inputs-red.log`：ASan heap-use-after-free；`inputs-green.log`：k=1/2/4/8通过。修为CopyFrom持有独立数据 |
| 实机十卡加载与一次目标前向 | `evidence/pp2-implementation-20261001/run-20261001-190732`：完成加载，PLE_HOST_BYTES=0；两stage各5rank到全局层23/47；GPU0→5明确cudaMemcpyPeerAsync、CPU_STAGING=0；RSS峰值8.6989GiB，VmSwap=0 |
| 第一次8K配置试跑（历史失败） | `evidence/pp2-implementation-20261001/run-20261001-190732/reviewed-result.json`：FAIL_RUNTIME；旧warmup采用top_k=10采样，未到API。保留作反证，不代表当前库。 |
| 正式8K + MTP k=1 验收 | `evidence/pp2-implementation-20261001/run-20261001-204855`：PASS；短请求391，8154-token长请求返回K314159，总8161；越界HTTP400；MTP请求期间6次；两stage终层23/47全rank；RSS峰值8.63GiB，swap0。 |
| 测试脚本判定 | `evidence/pp2-implementation-20261001/warmup-fix/runner-final-green.log`：14项CPU测试通过；不能用退出码0、ready、仅预热MTP或缺少任一stage/rank完成记录冒充成功 |

## 当前源码与库

已经有两套独立NCCL/worker、24+24层归属、按stage目标前向、GPU0→5交接、Stage1 MTP协调与Stage0前缀提交代码；协调器仍为串行接力，没有多请求真正流水线重叠。

本次新增源码修正：PP2 MTP预热使用贪婪档；分块加载补齐MTP两项pre_fc_norm和PLE三项norm的+1偏移；增加准入诊断。新增 `qwen4_pipeline_warmup`、`qwen4_streaming_norm` C++回归已通过，动态库已重编并用于正式验收。

当前可运行库为 `build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`，SHA256 `62705867a835532c07292c26ad425427c49ac79077d5a8ce6f9ef98a5a37626d`；ldd确认OpenSSL/SQLite来自fastllm6。该库已用于正式PASS验收。

## 未完成

- k=2/4/8，以及零/部分/全接受、取消、异常清理和双阶段一致提交。
- 两阶段完整启动缓存预留：ReserveServingCache/AcquireServingCache仍需支持本stage有效层与两个group，不能把--tokens=8192当容量验收。
- 全链统一加载预算：现有4GiB预算仅控制原始读取，合并/转换/切分/暂存尚未统一记账。
- k=2/4/8零/部分/全接受、取消、异常清理、两阶段一致提交和恢复。
- 真正独立有界队列、跨请求重叠、开放功能、SSD隔离集成、性能/稳定性及最终交付。

## 接下来

1. 保留本次PASS证据和新库SHA；不回退、不覆盖原始权重或其他项目。
2. 按计划继续验证k=2/4/8、接受分支、取消/恢复和真正多请求流水线；每档仍需同样门禁。
3. 完成ReserveServingCache双stage容量、全链加载预算和SM75 BF16实测，再做隔离SSD集成。
4. 不降低内存/显存保护，不静默关闭MTP，不把串行接力当成最终流水线重叠。

回放和回退入口见AGENT_HANDOFF.md；最近快照 `evidence/pp2-implementation-20261001/warmup-fix/prechange/manifest.json`。旧结果与日志均保留。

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
