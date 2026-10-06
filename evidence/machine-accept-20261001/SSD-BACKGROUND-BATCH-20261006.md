# SSD 后台恢复的集中产品改动与一次验收

用户目标：「SSD不应该影响缓存,不应该让用户干等」。SSD从始至终后台并行保存；GPU/RAM作为临时热缓存，先查本地，缺失后由后台读SSD，请求继续计算。

## 产品改动

`ff063faa`：`src/models/qwen3_5_persistent.inc:1342`让所有旧策略复用现有prefetch worker；`:2883`移除请求线程的存储查询和同步Import，仅本地未命中后登记值拷贝任务。CPU页、状态装配与后台promotion仍复用现有 `PrefetchWork`、`Import(hostOnly=true)`、`PreparePagedSpillPrefix(background=true)`，没有新增缓存或分配机制。

Python和native默认策略均为 `auto`，所有旧策略都共享后台恢复契约。不是强制never，不关闭后台读盘。现有后台writer及Capture/Export链保持原样，写盘不依赖RAM不足。

`src/models/qwen3_5.cpp:10556,10790`补齐已有DFlash proposal tokens/candidate IDs/probabilities的快照保存/恢复，使用已有字段和存储序列化；尚不能宣称这些字段是输出分叉的唯一根因。设备归属修复仍为前阶段 `90ee315e`。

`5e47d780`仅改统一验收：默认策略核对后台读取标识；长输出及logits门限完全不变。on阶段无损失败就不再加载restart模型，符合停止无效跑机要求。没有放宽输出、logits或性能门禁。

## 构建与验收批次

只构建一次：`cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..`，`make -j36 fastllm_tools`；`[100%] Built target fastllm_tools`，`error:`=0，架构75。C++库SHA256：`a7916cfb0e6d172628f26727438baf2876c0f3cda2b98730ecf773a63f1d34e0`；源和构建副本 `persistent_prefix.py` 相同SHA256 `886ddc794150a16cb3304df9ca6f2556e4a60e65bf4486ae22c7566f7de08282`。

一批运行既有T0 startup parser和policy检查，两者通过，再只运行一个新矩阵目录 `build-fastllm/ssd-throughput-v4/unify-matrix-20261006-r4-background`。页池8192、GPU5–9、DFlash开启、无额外coldcontrol和人工预热，默认auto。T0无法覆盖真实CUDA状态；8192 T1在原r2/r5和本轮r3已提前复现，因此不需长跑或打满资源。

验收尚未得出最终结论时不宣称交付。若无损失败即停止后续跑机，保留run、日志、结果；不消耗最终16K验收机会。

## 未完成事项

GPU热度淘汰仍为既有实现，RAM回填仍有H2D流同步；没有把它们宣称为已修复。磁盘读路径被搬离请求线程不等于所有无损门禁已通过。该批尚未测历史16K的新Y。

GPU空闲在新矩阵未完成前记 `X = Y`；历史实测X=3.940秒，对应Y未知。只允许最终无损通过后测真实16K一次，不能拿4.8K采样替代。

无破坏性操作或超出目标动作待批准；冻结worktree、TP5文件及模型权重保留，无push/rebase。

## 唯一统一验收结果：失败并停止

SSD off与on两组已完成，三项已观测无损门失败后自动停止，restart未启动。`512_output_ids_equal=false`、`512_repeat_ids_equal=false`、`off_on_logits=false`，logits最大差0.26171875（原门限0.02）。默认auto、后台读取实测已触发；此代码改动没有证明状态一致性问题修复，不能交付。

首次分叉：off/on {"zero_based_index": 40, "left_id": 102110, "right_id": 95896}；on自身重复 {"zero_based_index": 40, "left_id": 95896, "right_id": 102110}。

cold off/on 3.425/3.401秒，hot 0.247/0.269秒，RAM再访1.920/0.272秒。cold与RAM短输出在这一轮相等，但长输出不等，不能交付。

计数 {"on_record_page": 55808, "spill_success_pages": 20096, "restore_hit_pages": 1408, "lru_evicted_pages": 3712, "spill_pool_bytes": 536870912, "queue_dropped_tasks": 0}。SSD drain complete: durable=14 reused=1 failed=0 write_failures=0 degraded=0。后台prefetch已执行，未人工等待。

4.8K cold全卡严格0%busy最长采样跨度off/on为0.000/0.106秒；hot/RAM均0.000/0.000秒。100ms采样，非CUDA时间线；不能宣称彻底消除GPU空闲。历史16K实测X=3.940秒，对应新Y未测（该历史场景本轮未涉及，X=Y）；restart、磁盘独立审计、最终16K本轮未验。

停止所有后续跑机，不追加候选改动。原始日志、manifest、结果、logits和GPU采样已归档至SSD-BACKGROUND-BATCH-RAW-20261006-r4，缓存载荷保留在原run。GPU5–9退出后均0MiB。现有GPU淘汰策略和RAM回填同步尚未改，整体目标未完成。
