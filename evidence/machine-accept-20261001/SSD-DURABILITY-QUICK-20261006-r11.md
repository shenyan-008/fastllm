# 持续后台保存修正：快速验收33/33

用户目标：“SSD不应该影响缓存,不应该让用户干等”。最新要求：只做快速验收，256K由用户做。本轮不16K、不256K、不147456。

## 产品与构建

产品链70219541→85761bb5→d42655ad→9af7cb1d；后者修正新增重复result锁。当前产品HEAD9af7cb1d已实际验证，后续提交只归档证据。SM75、cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..、make -j36 fastllm_tools、Built target，error:0。库路径build-fastllm/tools/ftllm/libfastllm_tools.so，SHA256d4aa5cccda981b1ea2ada4d4b1390cbc740d3b674c51079bf8ac252d5b663c4c，与r11 manifest一致。

必要产品改动：

- persistent.inc:1712每个合法预填快照提交可恢复检查点；:1859请求不因临时预算拒收/等待；:2601现有writer在后台进行Coordinator准入和:2098有界copy窗口字节预约，保留未拷贝GPU页与不可变快照。
- disk_prefix_cache.cpp:1778 CommitTracked复用原CommitResult，只有实际COMMIT或durable复用才回调；既有3参数接口及盘格式保留。:2694失败存储作业保留原packed linear/DFlash/KV状态和剩余暂存数据，:2838统一收尾只持既有pipeline锁、不重取result锁。
- spill.inc:57沿用RAM LRU，只淘汰已确认SSD备份的可恢复页；:82按真实paged页键关联持久状态，普通文本与Query/Record一致。后台搬运容量等待仍持有GPU源引用。SSD来源副本保留来源标记，可从日志确认完整回填路径。
- persistent.inc:1233与:1587热请求的最新hint通过既有writer更新既有metadata，按请求时间排序。prefetch.inc:59的GPU promotion同时try-lock原dict/forward锁且确认无活请求，忙则保留RAM并让当前请求继续计算；没有新增请求等SSD、没有盲加restore fence。

参考SGLang backup-before-demotion、vLLM引用保护与低优先级搬运、LMCache异步回填；只补原队列、回执和所有权，没有第二缓存/分配器。

## 实测

唯一当前快速run：unify-matrix-20261006-r11-durable-backup，8192页池、GPU5–9、同一corpus。host准入128MiB、copy pin2MiB用于提前覆盖容量约束，RAM池512MiB。原27门加RAM溢出→同进程SSD读回→原前缀SSD来源RAM回填→再热命中的6门，合计33/33、all_pass=true。未设测试侧NCCL，产品默认fixed NCCL；无prefix缓存关闭cold预热、never、人工等待预取或门限放宽。

512-token off/on IDs和repeat一致，off/on及repeat logits最大绝对差0.0；多模态首/中/尾、32-token双并发对照、重启输出均相同。

|请求|SSD off秒|SSD on秒|
|---|---:|---:|
|cold-A|3.405591|3.391031|
|hot-A|0.242990|0.282912|
|ram-A|1.883912|0.274123|

SSD读回后的disk-revisit-A0.262597秒、disk-hot-A0.253584秒，均4736/4842命中，输出[100669,1710]与cold-A相同。重启首请求0.387581秒、hot0.261640秒，均4736/4842命中且相同输出。

RAM满512MiB，lru_evicted_pages=8448；GPU→RAM spill_success_pages=20176，restore_hit_pages=2918，queue_dropped_tasks=0。同进程SSD后台prefetch startup=0分别1347.8ms与1170.9ms，随后原前缀SSD来源RAM实际promotion1510页（ssd_copies=1510）。前一次纯RAM回填1408页(ssd_copies=0)，两者日志可区分。没有用重启来代替同进程回填证据。

后台drain durable=12 reused=6 failed=0、write_failures=0、degraded=0；admitted=terminal=18、credit_balance=0，预填保存与热请求并行。D2水位的后台defer28次、wait_ms=30真实触发，未变成丢点；host Coordinator credit_denied=0，因此不能声称这轮真的触发了host准入拒绝等待。重启产品后台预取warmed=2。

独立磁盘审计12 roots、158 blocks、846对象、published_refs_unreadable=0、catalog/journal一致，全部通过。CPU实际提交/复用/失败回执和原RAM淘汰函数、失败owner保活探针r6通过；未ack/failed副本不允许淘汰，ack仅在durable root已可见后触发，且在后台线程。

## 窗口与实际限制

本轮四张target卡约100ms采样，off/on/restart各请求的最长严格0%利用率跨度均0.000秒。这不是全五卡CUDA时间线，不能证明绝对零空闲。当前产品没有新的历史16K X/Y，按本轮边界X=Y；旧a9be04ba库实测历史3.940→0.000采样与CUDA无活动0.107/无kernel0.356秒，不能代替本次新库。

请求路径无同步SSD读写/容量等待是代码保证；后台写仍需时间，所以不能承诺计算结束瞬间已fsync，不能保住断电前尚未持久化的在途数据，也不能承诺任意持续超载仍无限不等、无限不丢。热请求本轮约多39.922ms，绝对0影响未证明；不以33/33代替这个事实。

本轮已修临时压力直接skip、RAM未ack最后副本降级、同进程SSD回填不可观测这三项明确缺口。临时host反复拒收与硬件I/O错误的完整GPU端压力恢复不由本次33门穷尽；超过物理容量需要资源背压，不能用无界承诺代替资源事实。256K由用户验收，不宣称256K通过。

## 留档与资源

r8两门重启失败、r9三门无损失败、r10因本AI新增重复锁及时主动停止，原日志/verdict/cache均保留，并按阶段提交；探针辅助构建r3/r4错误和r5/r6通过也保留。r11原始日志/json/logits与逐文件SHA一致的副本一起归档，无原始资产删除。主产品无未提交修改；TP5计划及两个bak、冻结worktree均不改不提交。没有push、rebase、合并远端或硬件reset。GPU5–9已全部0MiB，当前无自有模型/构建/采样进程。只交快速验收结果给用户做256K；本轮不再起实机或补验。
