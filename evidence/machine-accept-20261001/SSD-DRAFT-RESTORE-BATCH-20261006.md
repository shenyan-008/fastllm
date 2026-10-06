# DFlash 恢复设备修复：统一验收

用户目标：「SSD不应该影响缓存,不应该让用户干等」。默认 SSD 始终后台保存；GPU 保留热数据，GPU 放不下时保留 RAM，GPU/RAM 未命中后由后台 SSD 读取并预热。前缀缓存为主，SSD 为持久化辅缓存。

## 本次范围与版本

产品提交 `90ee315e`，`src/models/qwen3_5.cpp:10767` 复用已有 `Qwen35DFlashDraftDeviceOr`，使快照恢复与草稿预填、append、decode 使用同一张卡。只有5行新增、2行替换。未修改页池淘汰算法，未引入另一套缓存或分配器。

无 speculative 的压缩对照：新目录 `state-locator-20261006-r6-nospec`，512-token 两次输出相同，真实 spill=8192/restore=768。T0无法覆盖真实CUDA tensor及 speculative commit；8192 T1在既有 r2/r5 中已提前复现失败。该干预同时切换了调度器，命中4096而DFlash为4736，因而不能宣称设备遗漏就是全部根因。定位配置没有用于产品验收。

构建：`cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..`，`make -j36 fastllm_tools`，日志 `[100%] Built target fastllm_tools`，`grep -ci 'error:'`=0，CMakeCache架构75。库SHA256：`8520db8e7ffaa8a28c19534812fb0dee5e4fd9715c7e5c6d12513a96c3807b4b`。

## 调用链审查

- 后台写盘与RAM不足无关：`TryRecordPagedPrefixCacheExtra`在预填检查点调用 `Capture`（`qwen3_5.cpp:10641`）；`Capture`登记页引用并交现有lane队列（`qwen3_5_persistent.inc:2027,2080`），`Work:2753`调用`Export`。默认长度/重复门槛关闭，默认请求路径pin等待关闭；并非等RAM不足才写SSD。
- RAM备份：`qwen3_5_spill.inc:280`在现有 `PagedCacheManager`锁内 `PickLocked`后入队，后台D2H完成才释放引用；专用store/load流均使用最低优先级（`:226-227`）。对应vLLM prepare_store/prepare_load和SGLang命中pin/备份后降级；现有实现不另造缓存机制。
- 默认请求读盘：`qwen3_5_persistent.inc:2892-2914`只排后台任务，实际存储访问在 `qwen3_5_prefetch.inc::PrefetchWork`。后台恢复发布CPU页及不可变快照，GPU预热使用 `GetUnusedPageIndex(..., onlyFree=true)`，不淘汰GPU热缓存。没有在验收中强制restore_policy=never；它是产品现有默认策略，后台读取并未关闭。
- 必须如实区分：RAM命中时H2D仍在请求线程等待流完成（`qwen3_5_spill.inc:467`），这不是SSD读盘等待，其实际空闲/延迟影响要由验收衡量。旧显式auto/always路径仍可同步Import，不能将默认路径结论扩展到那些配置。
- 仍有既有边界：RAM备份队列16384满时拒收（`:272`）；GPU victim不是LRU。它们没有被本次对照证实为输出差异根因，本次不混入改动或宣称已修复。启用SSD后的无损成品仍待验收。

## 一次统一矩阵

新run：`build-fastllm/ssd-throughput-v4/unify-matrix-20261006-r3-draft-restore`，只运行一次。保持DFlash开启、相同NCCL数学路径、8192页池、GPU5–9、真实corpus、默认SSD/L2配置，保留全部27门禁。一个矩阵同时覆盖off/on/restart、cold/hot/RAM、512-token输出及重复、native logits、三种多模态放置、双并发、后台prefetch、spill/restore和drain。请求前不等预热，不插额外cold control，不放宽门禁。

若矩阵失败，停止下一次实机重试并汇报。只有该轮无损通过才可进入唯一一次历史16K性能验收；不能拿4.8K的GPU采样代替16K。

GPU空闲当前 `X = Y`（本修复尚未测）。历史实测X=3.940秒，对应新Y未知。产品未交付；没有破坏性或超出目标的动作待批准。

构建CMake日志曾误写 `/tmp/fastllm-cmake-r6.log`，已完整复制到本目录 `CMAKE-D-FLASH-RESTORE-20261006.log.txt`；原文件未删除。后续日志均写工作仓库。

## 统一矩阵结果：失败

27门23通过，四项无损仍失败，`all_pass=false`。`512_output_ids_equal=false`（零基索引41起分叉）、`512_repeat_ids_equal=false`、`restart_ids_equal=false`、`off_on_logits=false`（最大差0.39453125）。草稿设备修复不是完整根因修复。

短请求耗时off/on：cold 3.428/3.571秒、hot 0.288/0.282秒、RAM再访1.938/0.238秒；但RAM A输出off为[100669,1710]、on为[100669]，不能因耗时变快算通过。重启首请求0.493秒、命中4736/4842、输出[100669]，与off冷请求不等。spill=20096，restore=1408，RAM峰值536870912字节。

4.8K冷/热/RAM请求的严格全卡0%采样跨度off/on均0.000秒，即X=Y=0.000；restart-first为0.105秒。采样间隔100ms，不能代替CUDA时间线；历史16K对应Y仍未知。

停止动作发生前runner已完成三阶段并写出失败verdict，没有任何进程实际收到SIGTERM；`early-stop.json`中的措辞不能作为提前终止的证据。完整verdict和原始日志保留，未做16K，之后没有重跑此目录。
