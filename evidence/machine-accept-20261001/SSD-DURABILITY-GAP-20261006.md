# 持续后台写入与零丢缓存保证：范围纠正

目标：“SSD不应该影响缓存,不应该让用户干等”。用户要求SSD全程后台并行写入，GPU/RAM作热缓存，不能用两轮有限成功数据推导任何压力下均不丢缓存、绝对0影响。

本轮仅核对当前master a9be04ba代码与已提交原始证据；无产品代码改动、构建或新实机run。窗口X=Y，未重新测量。此前“全部目标完成”的结论过宽，以下未完成项优先于先前报告的整体完成判断；原verdict与原始数据保持不变。

## 当前已证实

Qwen35PersistentCache::Capture在src/models/qwen3_5_persistent.inc:1639收集页引用和检查点；:2059提交既有lane队列；后台Work(:2747)、Export与Store负责D2H、hash及Commit(:2491)。请求不会逐次等待SSD durable后才继续。SSD写入独立于RAM是否达到容量限制。

压缩r7：27/27、drain durable=12 reused=3 failed=0 degraded=0，admitted=terminal=15。最终16K r2：15/15、durable=8 failed=0 degraded=0，admitted=terminal=8。两轮范围内无检查点丢失、无不可读持久引用，不能扩展为任何工作负载都无丢失保证。

RAM池限制512MiB、r7 lru_evicted_pages=3712是真实RAM淘汰。r7同进程后台prefetch startup=0读取4736token、1353.1ms，也真实触发（on/worker.log.txt:338）。但缺少把被淘汰的特定同一前缀、SSD回读、之后GPU复用串起来的独立因果门禁，不能用重启命中代替它。

## 不满足严格保证的当前路径

1. 并非每次forward/每个token立即可持久化：Capture(:1661)要求合法页对齐、长度不超过输入及可用chunk；:1704以checkpoint间隔、尾段或多模态边界决定可恢复检查点。尚未持久化的在途数据与已durable副本是不同状态。不能保证突然断电后保留未持久化部分。
2. Capture(:1855)队列达到16、host预算不足或Coordinator不受理时会write_skipped并return；:1950连一个导出窗口都超过pin预算也跳过。已受理作业默认把预算等待放在writer，不等于没有拒收路径。
3. Export的waitWindowPinBudget(:2246)后台预算等待超时抛错；Work(:2779)记录失败/降级、清理writer/引用。不能据“请求不等盘”推导“后台永不失去待保存检查点”。
4. Qwen35SpillEvictFor在src/models/qwen3_5_spill.inc:50只按RAM容量及LRU删pool条目，没有检查该前缀已durable或最后副本有受保护、可完成的落盘所有权。现有SSD导出任务有独立GPU/host所有权，但RAM淘汰并没有显式关联它；若检查点未受理或后台失败，当前无法证明随后双层未命中时SSD一定可读。
5. Capture请求侧仍有身份/选页/快照/引用/event/队列工作和mutex，并非绝对0开销或所有锁等待均0。既有16K冷/热分别增加0.221959/0.038936秒；CUDA有0.107139秒初始无活动间隙。移除请求同步SSD读取不能当成0影响证据。

重要补正：src/utils/disk_prefix_cache.cpp:3006的CancelOldestPending名称容易误导。当前实现只减pipelineHeldBytes并设bytesReleased=true，保留FIFO作业继续PrepLoop→actor→发布，不取消实际写。不能仅凭函数名把它认定为检查点丢弃。其额度账与实际驻留字节差异有ResidentQuotaReleasedBytes只读观测。

## 下一步边界

必要后续是复用现有Coordinator/页引用/Commit状态，使RAM最后副本淘汰与持久化所有权一致，并在同一压缩T1证明特定旧前缀的完整回读复用链；T0可先覆盖拒收、超时与所有权状态，无法覆盖实际GPU tensor传输。所有修改必须最小化、一起实现与集中验收。此文不代表已实施修复，不重复最终16K；额外实机资源须避开其他项目，破坏性操作仍不能自行做。
