# P0 原生实现设计：经审查修订的 F1–F5（2026-10-22）

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **S01复审修正：** revision1有测试产物但主审发现超时提前释放及oracle漏检，PASS_CPU不成立；S02禁止开始。下一步只按[V2-S01 revision2详细工单](inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)修CPU模型。报告/原始事件/收据必须落盘，文件为唯一交接依据，主审独立文件ALLOW_S02才放行。下方“R1未实现/只有START”是修正前历史，不再代表现状。

> **逐卡派工更新（V2）**：[V2逐卡实施总入口](inference-p0-subplans-v2-20261022.md)，25主线+4可选F5+3补证卡；每卡独立plan/prompt/实现/硬验收/回退/收据。用户一次只派一张，做完就停；当前从V2-S01开始，不自动在同窗口推进全部F1–F5。旧S00–S17与V2编号不能混用，原件保留。本次只拆文档，未执行卡。

> **实施交接更新（2026-10-22 10:29 +08只读核验）**：方案和设计已经先落盘，R0工具修正有6+37项CPU通过收据；**R1/T0仅写过START声明，没有模型测试源码或完成收据，F1–F5原生代码均未开始**。下一位从R1/T0继续，禁止把43项工具测试当作F1所有权/CUDA正确性验证。完整接续见[实施提示词](inference-p0-implementation-next-window-20261022.md)。最新现场/文件SHA/验收链见`logs/p0-implementation-handoff-20261022T022816Z/`，旧09:11 PID只留历史。
> 本文是实施前设计，不是代码变更或性能验收报告。与 `inference-p0-fix-plan-20261022.md`、`inference-p0-handoff-20261022.md` 配套。
> 审查修正阶段已完成文档、probe/离线分析/执行guard纠错；本轮仅做交接文档更新与只读复核。F1–F5没有新增C++/头文件改动，没有构建、启停、部署、请求或GPU实验。原始证据与失败记录保留。
> 本文中的新类型、接口、开关和指标均为待实现合同，不得写成现有能力；每个阶段须先满足前置证据，再单独取得相应运行授权。

## 1. 修正后的问题边界与证据

### 1.1 先分清三种状态与两种拷贝

| 对象 | 当前入口 | 已核验事实 | 尚未证明 |
|---|---|---|---|
| target 线性卷积/循环状态 | `src/models/qwen3_5.cpp:5296–5379,10883–10896` | 快照支持 CPU 与 CUDA；CPU 分支走 CopyFrom，CUDA 分支走 D2H，不能从函数名判断现场设备。卷积历史在15243–15253更新，循环状态在15932–15950参与GDN。 | 该次轨迹中 target 状态实际位于哪里、dtype/strides、真实字节数，以及其 CPU 复制耗时。 |
| DFlash 草稿 KV 状态 | 同文件10914–10932，实际CompactTensor在5235–5293 | 逐head拷贝；5层×K/V×8heads=80片。配置 `/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2/config.json:26,42–43,51` 为head_dim128、5层、8heads、滑窗2048；31537、31554–31558压缩到2047token。 | D2H采用何种方案后能减少多少host等待，须分解生产者尚未完成的等待与真正的搬运/调用成本。 |
| target 中间层 hidden | 同文件14059–14074、31269–31281 | 只由first TP rank捕获5个feature，各为2048×5120×2B=20MiB，再送给草稿设备。 | 物理PCIe路径与实际直传能力；不能只凭cudaMemcpyPeer API证明没有内部staging。 |

只读复算原始数据 `logs/p0-nsys-16k-20261022-c/nsys-16k.sqlite`，以 kernel gap 200.212945–200.313524s 为稳态样本，按 runtime correlationId 关联 MEMCPY：

- 80次524032B D2H来自device4（物理GPU9），对应 `2047×128×2=524032B/head`，合计39.98046875MiB；不是“81个512KiB的target TP快照片”。
- 同一89次cudaMemcpy API总36.484099ms中，80次上述D2H API合计约10.20ms；一个8192B H2D API自身等待22.822444ms。不能把36.5ms全部当成40MiB D2H传输时间。
- 全预填窗口device0–3未见所宣称的target线性状态分片D2H；device0的大D2H是每块5次20MiB hidden。无D2H只排除了该传输归因，并不证明“没有target快照成本”或“状态一定在CPU”。
- 10次cudaMemcpy2D各搬4MiB D2D，位于device4；0.0ms是打印精度，不是0字节，必须保留数据搬运。
- 预填窗口为10.114278561s，kernel忙8.777841832s；完整窗口idle=1.336436729s，即13.2134%。旧1.246s/12.3%漏掉约90ms，不能继续作为门槛分母。

上述数字是对既存证据的复算，不是新运行结果。实施时必须保存实际SQL、窗口端点、枚举和原始返回值，不能仅引用本文的四舍五入值。

### 1.2 不能合并的因果

草稿投影/物化先产生GPU工作；随后同步H2D或D2H API可以为这些工作付款。消除该API等待不等于消除前面的GPU计算。target、draft、snapshot、trie publication、SSD Capture/packing分别记账，不相加重复计算；新指标同时给wall时间与非重叠timeline。

## 2. 阶段与唯一变量

| 阶段 | 唯一改动 | 前置条件与验证边界 |
|---|---|---|
| D0 | 完善只读归属、接口与预算 | 不起服务；锁定target/draft的实际状态设备、F2扩容归属、所有权和关停协议。不能把下述设计当作已实现。 |
| D1 | F1a：草稿快照采用有界pinned staging、逐head异步入队、一次完成join | 保持物化同步、检查点同步、chunk2048和原有CUDA数据搬运语义；先CPU所有权/调度模型，再经授权16K单变量验证。 |
| D2 | F2：仅修已经归属的草稿KV扩容策略 | 与D1分开包、分开A/B；保留每次必需的旧KV复制，不混入target快照或全局内存池重构。 |
| D3 | F1b：按generation冻结快照并后台完成 | D1正确性成立后，先完成联合checkpoint、生命周期、队列与关停设计；不得只给现有metadata worker加裸CUDA指针。 |
| D4 | F3：仅在确认现有peer路径的限制后选择一项修法 | 无直传能力时不重复实现现有peer探测；投影迁移须另做语义和资源评审。 |
| D5 | F4：中间块草稿物化旁路 | 联合checkpoint和request-owned hidden已实现且回放通过后，再单独增加重叠。 |
| 产品项 | F5保持现值 | 现参数不是独立快照频率。未经产品批准不引入新门控。 |

不同时实施F1a与F2，不用阶段累计收益反推某个单项收益。每阶段固定包SHA、数据SHA、状态设备清单、开关、队列上限、窗口和停止条件。真实定位优先T0；T0不能覆盖的CUDA时序才进入经批准T1/16K。100K只用于全部短验证通过后的最终验收一次；失败立即保留证据并返回T0/T1，不在定位中重复长跑。

## 3. F1a：只采用“多片Async＋一次join”路线

### 3.1 明确不把两条路线混成一个收益

本阶段保留CompactTensor逐head的有效数据几何：将80个有效head区间直接D2H到pinned staging的连续目的区间，使用每实际源设备一条copy stream，批量enqueue后只等待该generation的完成事件。不先D2D聚合，也不宣称“只做一次D2H DMA”。“先D2D打包、再单次D2H”仅在F1b另评估，并有单独的bytes/API/耗时指标。

优先处理 `qwen3_5.cpp:10914–10932` 的草稿快照，新增协调器收集10个KV张量的80个head区间，保留 `strides[0]`、有效token长度、dtype及transposed语义。不能把扩容后的head stride当紧密stride整块拷贝。尚未证明target热点前，保持 `Qwen35SnapshotCopyCaches` 原路径；只补必要诊断，不同时改其存储策略。

### 3.2 pinned staging不直接交给Data所有权

待实现对象：

- `PinnedLease`：持有cudaHostAlloc返回的基址、容量、设备/模型命名空间、generation和状态；唯一正确deleter为cudaFreeHost。禁止对切片delete[]。
- `FrozenCopyDescriptor`：每片源设备、源地址、源stride、有效字节、目的offset，以及源owner/producer event；job不得引用栈上descriptor vector。
- `CheckpointGeneration`：model id、request id/native handle、单调generation、cachedLen、tokens、page/media keys、match identity、target state和draft state版本。
- `SnapshotArenaPool`：按进程统一预算，不能仅按device全局复用同一地址且无租约。

本路线最终快照仍使用普通Data自有CPU存储：D2H完成后，将staging中的有效数据复制到按原dims/strides构造的普通Data；普通Data继续使用现有new[]/delete[]合同。该CPU memcpy的成本必须计入F1a wall时间。这样无需把pinned切片直接塞进 `Data.cpuData`，也不借用isFake掩盖所有权问题。

危险的现有语义必须显式记录：`src/fastllm.cpp:2318–2323,2549–2554` 以delete[]释放cpuData；CopyFrom在1257、1279–1285会释放或覆盖目的存储；ClearTensorParallelLayout在2584–2589仅改元数据。本方案不修改这些通用Data语义。

### 3.3 硬上限、不可变与降级

D1针对草稿的初始硬配置为：进程pinned staging预算128MiB、最多2个lease、每个lease最多64MiB，包含排队和正在执行的任务；一次草稿快照有效载荷约40MiB。该值是设计上限，不是实测申请结果。多model共用进程预算，不能每个model再无限复制预算。

同一lease完成D2H、复制到快照自有Data、且全部读者释放后才能复用。arena扩容必须申请新owner，旧generation仍保有旧owner；禁止realloc后让旧slice悬空。超过预算、无slot或pinning失败时，在任何异步任务提交前退回现有同步路径并记录原因，不超额分配、不静默丢检查点。分配或复制中途失败则等待已提交copy安全终结，丢弃整个未发布generation，记录真实错误。

MAX_RECORDS=8和MAX_PER_REQUEST=4仅限制快照容器，不能作为总活跃owner上限：`qwen3_5_persistent.inc:270,2025` 的SSD job持强引用；目标CPU快照、草稿快照、打包副本和在途worker都另计。

### 3.4 跨流的完整依赖

每个实际源设备都必须具有：

1. 在真正产生该状态的stream上record producer-ready；TP状态需要在实际TP worker上record，不在无关scheduler stream上冒充。参考 `qwen3_5_spill.inc:929–936`。
2. copy stream等待该producer-ready，再enqueue所有有效head D2H。
3. 该copy stream记录copy-complete；只有copy-complete成功且CPU对象构造完整后，该generation才允许valid/publish。
4. 源owner必须活到copy-complete。任何下一块覆写同一源状态都必须在copy完成之后；D1保留同步join，因此本阶段不声称与下一块target重叠。
5. 跨多个设备的generation只有全部完成才ready，失败时也必须join所有已经提交的设备操作。

`MultiCudaRunDeviceCallbacks` 的host callback结束不是自建copy stream完成：`multicudadevice.cpp:477–490`只对worker/caller当前流串接completion event。专用stream必须独立建立上述依赖。

### 3.5 指标与独立回退

待新增独立开关 `FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC`，默认off；与现有 `FASTLLM_ASYNC_L1_PUBLISH` 无关。后者只控制basellm.cpp:906、984–998的trie metadata，不是快照复制回退开关。

每个generation记录src device/bytes/head count、producer-ready时间、enqueue wall、copy-complete、CPU pack/copy wall、publish wall、pinned峰值和fallback原因。SQL分别核对runtime API、MEMCPY方向/bytes、GPU9 kernel及target gap。不能用“89 API耗时下降”单独证明D2H带宽变快；8192B H2D等待的22.822ms必须保留单独归属。收益在实测前写“未验证”，不预填8–10ms。

## 4. F1b：影子槽与后台联合checkpoint

这是独立于D1的第二阶段。可采用已有runtime API进行D2D打包到设备影子槽，再将连续冻结副本D2H到上述pinned staging；该路线重新计量D2D字节、source-ready等待、D2H字节和额外GPU驻留，不继承D1的性能数字。

### 4.1 job持有完整且不可变的边界

现有 `include/models/basellm.h:297–300` 的PagedPublishJob只有tokens、extraKeys和items；`basellm.cpp:776–785`只做RecordRange且吞metadata异常。不能把裸context/Data指针塞入该job并沿用best-effort异常策略。

待引入有界CheckpointJob，持有generation、target CPU冻结副本或GPU影子lease、draft GPU影子lease、每设备producer/frozen/copy事件、完整身份/媒介/提案元数据、paged page引用lease和明确错误状态。任一source来自可变CPU Data时也必须在边界复制到自有存储，不能后台读下一块会改写的CPU地址。

所有需要的上下文字段在请求线程冻结；后台不得调用现有Capture(context,...)读取活context。实施前逐一审计 `qwen3_5_persistent.inc:1941起` 的Capture、Prefix、SavePrefetchContext及准入字段，定义值对象接口 `CaptureFrozen`。不能先删context、再靠public request id找回来。

### 4.2 状态机与发布

状态为Reserved→Freezing→Frozen→Copying→Ready→Published→Retired；另有Failed/Cancelled终态。Ready之前所有snapshot.valid=false；tokens、cachedLen、identity、target state、draft state必须同属generation。snapshot容器、trie metadata和SSD Capture不得看见“target为k、draft为k-1”的组合。

先在无全局发布锁时完成所有copy与Data构造，成功后才短锁发布。分页引用在入队前显式保活，直到记录完成/失败清理；只复制page index数字不等于持有page生命期。若RecordRange逐层失败，不能把半成品宣告完整checkpoint；消费者必须经统一ready generation检查，且失败记录保留。

### 4.3 槽、事件、内存与背压

队列硬上限为每model最多2个未完成generation（排队+执行合计），并受进程pinned 128MiB预算约束；多请求竞争同一有界队列，不为max_batch8自动开16个GPU槽。

影子槽必须在真实块尾状态产生之后、下一次原地写之前完成D2D。producer stream等待freeze-complete后才允许下一块写源；D2H worker等待freeze-complete；slot只有copy-complete且所有GPU读者结束后才可再写。每设备事件与request/generation一一对应，不允许重用event造成ABA。

草稿GPU9双槽有效载荷约2×40MiB，另计对齐与allocator开销。target侧只有在证实源位于CUDA且确需影子后才按实际dtype/shape分配；不得预称“76MiB/卡是唯一显存增量”。若target原在CPU，GPU shadow不是其默认修法。

槽池按设备/shape/dtype严格预算；容量不足时同步降级并记录。所有数字包含当前普通快照、pinned、GPU影子、SSD打包与引用延寿的重叠峰值。gpu_mem_ratio0.96不是剩余空间保证，预算不通过就不启用F1b。

### 4.4 join不能依赖TryRecord的成功路径

槽管理放在独立请求/任务owner中，不能仅在“下一次TryRecordPagedCache”里join：basellm.cpp:831–832、848–850，qwen3_5.cpp:10815–10861均可早退，36991–36994可abort后直接跳出。

join/取消必须覆盖：槽再分配、下一次写同一shadow、查询/恢复需要该generation、第一次decode、abort、错误、RemoveResponseContext、flush、请求销毁、模型关闭。正常完成和取消都等待已提交CUDA操作达到安全终态后释放资源；取消仅禁止未发布generation对外可见，不能提前释放其buffer。已发布且完整的旧前缀无需因之后abort被错误判为污染。

F1b使用独立待实现开关 `FASTLLM_ASYNC_SNAPSHOT_CHECKPOINT`，默认off；关闭前drain/取消在途任务。单独回退到D1，不借现有L1 metadata开关冒充。

## 5. F2：GPU9草稿KV扩容的强候选与修法边界

### 5.1 已有强匹配，不写成唯一调用栈已证

配置sliding_window2048、checkpoint block8时，`qwen3_5.cpp:698–710` 给allocationUnit=512+8=520；`713–743`：

- 首块2048token，向上取整容量2080。
- 第二块需累计4096token，向上取整4160。
- 5层K/V共10个缓存；旧数据每项 `8×2048×128×2=4MiB`。
- `src/fastllm.cpp:2457–2489` 的Expansion正是MallocSpace→cudaMemcpy2D→Free。
- 第二块后按 `qwen3_5.cpp:31554–31558` 压回2047，后续2047+2048=4095≤4160，因此仅该边界扩容。

这与轨迹10组4MiB D2D高度吻合；尚无栈/完整allocation geometry关联时，结论仍标“强候选，唯一归属未证明”。可先只读确认runtime相关bytes、设备、顺序与现成日志，禁止以API显示0.0ms断言0字节。

### 5.2 若归属成立，仅改这项容量策略

不引入泛化进程CUDA池。优先评估：只对确定进入长prefill且将追加下一完整块的request，按现有520单位提前保留最终需要的4160容量，保留全部旧KV数据及stride。申请发生在哪个阶段、是否把同样的264ms搬到首块前，必须通过独立wall区间记录回答；不能把移动空档当消除。

当前10份KV从2080到4160，每份对应约4.0625MiB→8.125MiB；十份约40.625MiB→81.25MiB。提前保留增加首块驻留约40.625MiB/request；8个同时处于该状态的request约增加325MiB，尚未含临时tensor/allocator保留。增长时新旧共存峰值和其他草稿workspace另计。若预算不满足则保留原增长路径，不压低门槛。

任何改动必须保留实际4MiB复制；若提前分配后免去的是后续重新分配与复制，必须证明数据在新容量中从一开始被正确写入。记录alloc/free次数/size、KV dims/expansionDims/strides、ptr生命周期、池/allocator驻留与进程退出余额。独立待实现开关 `FASTLLM_DFLASH_LONG_PREFILL_RESERVE_KV` 默认off，不能由F1a开关联动。

## 6. F3：先解释已有peer路径，再考虑缩小输入

`qwen3_5.cpp:31269–31281` 五次搬运源于5个捕获feature；不是五台设备。现有 `fastllm-cuda.cu:6513–6518,6557–6566`已探测peer并调用cudaMemcpyPeer；`6522–6537`还支持FASTLLM_CUDA_FORCE_STAGED_COPY；fallback在6600–6625。需要区分“应用调用peer API”“硬件允许peer”“实际没有host staging”三个命题。

实施前补齐实际CUDA_VISIBLE_DEVICES映射、正确方向的peer capability（现wrapper查dstId,srcId）、force-staged开关、peer返回码/失败原因、GPU/PCIe拓扑及correlation下物理传输证据。现有wrapper已覆盖探测→peer→fallback时，不再复制一遍同逻辑声称优化；peer不可用时维持有界staging并如实保留200MiB的总D2H+H2D载荷。

“只传投影后小张量”不是纯搬运替换：`qwen3_5.cpp:31222–31238,31343–31350`使用五特征拼接后的fc及RMSNorm。若把投影搬到target卡，需证明权重放置、FP16/BF16转换、五特征联合投影、加法顺序、RMSNorm与草稿KV/提案语义等价；新增target计算和权重驻留必须计入预算。没有数值回放与完整输入依赖设计前，不将其列为已确定实施项。

若之后把现有同步peer改async，必须另定义producer-ready→copy-complete→draft-consumer事件与源lease。不能删掉现有同步后又不补依赖；graph capture时现有NCCL graph peer路径 `src/devices/cuda/fastllm-cuda.cu:6546–6554`必须保持兼容。F3独立开关与退回现有wrapper，默认off，不与F4合并验证。

## 7. F4：草稿旁路依赖联合checkpoint，不能只等decode

### 7.1 正确性约束

中间块不调用RunDFlashDraft的结论成立（qwen3_5.cpp:36942–36947、37103）；Append仍做投影、物化、滑窗压缩和committedTokens更新。原checkpoint在10907–10912要求draft committedTokens==currentLen，10914–10943复制相应draft KV。若将append丢后台但仍立即checkpoint，要么拒绝该检查点，要么在那里重新等待；“仅第一次decode前等待”既不完整也不能保证收益。

沿F1b的联合generation继续设计：边界k冻结target状态并转移hidden输入owner，draft lane按request有序处理k，产出同generation的draft状态后冻结；后台只有target和draft都ready才发布k。允许k+1 target计算时，不能让k+1 draft改写k尚未冻结的KV。最后块真正的proposal仍须完成后交付，并且decode只有获得同request最后generation的完成栅栏后进入。

### 7.2 hidden owner与锁序

现有captured vector是model成员。releaseDFlashHidden在36853–36860释放；37114立即调用，下一块37051再次调用，异常37166、abort37177也清理。旁路线必须在提交时把本块captured Data转移到request/generation-owned对象；其GPU读者完成前不得FreeSpace、resize或复用。stagedTargetHidden/combined等临时对象也要按事件延寿，不能引用原函数栈。

现有mtpCacheMutex覆盖append（36927）和checkpoint（10905），restore先拿全局snapshot锁后拿mtp锁（11100、11141）。新路径不引入反向嵌套锁：预留slot/预算在拿mtp锁前完成；锁内只验证generation、提取稳定owner和更新受保护元数据；不在mtp锁、snapshot锁、pageIndexLocker或queue mutex内等待CUDA事件/worker join。copy、构造、等待在锁外，最终快照发布短锁。每request draft lane有序，不用长持模型全局mutex串行化全部8请求。

文本scheduler另有 `qwen3_5.cpp:25558起` 的eraseLongPrefillDraftCache等路径；不能只改multimodal37110便宣称文本、decode、restore、warmup均覆盖。独立待实现开关 `FASTLLM_ASYNC_DFLASH_PREFILL_MATERIALIZE` 默认off；开启前必须完成全部入口审计。

### 7.3 请求移除与模型关闭的顺序

当前Qwen3_5析构9593先调用ShutdownRuntime；basellm.cpp:1204–1210直接删除contexts，base析构1215才StopPagedPublish；Qwen3_5随后还会停止persistent/TP、删除快照/slot。该顺序不能直接承载新增GPU/snapshot/draft任务。

实施必须将“停止调度并join scheduler”与“删除contexts”拆成明确步骤：

1. 停止接收新请求/新checkpoint任务，quiesce scheduler，禁止再提交新工作；不持有任务所需锁等待。
2. 按request完成或取消draft/checkpoint任务；等待已提交CUDA操作安全结束，禁止取消后释放正在读取的源。
3. drain既有paged metadata publication；让已完整checkpoint向persistent完成必要交付，然后drain/stop持久化与spill。
4. 确认pending jobs=0、slots无在途读写、引用已归还，再执行OnResponseContextRemoved与context删除。
5. 最后停止TP workers、销毁snapshot/slot/pool/CUDA/model。错误也走相同所有权收尾，不以超时直接delete在途资源。

单request RemoveResponseContext亦需独立fence，覆盖abort、异常和restore替换；避免将一个慢请求的等待放在锁内阻塞其他请求。已有`src/models/basellm.cpp:817`全局Flush不是新增GPU任务的完成证明。服务停止仅在后续明确授权下使用精确PID三重确认与SIGTERM；SSD drain耗时属于关停证据，不等于卡死。

## 8. F5：保持2048，撤销“现参数上调即快照减半”

`qwen3_5.cpp:5062–5065,11207–11216` 的SNAPSHOT_INTERVAL_PAGES钳chunk；默认base在9438为2048。`10858–10860`实际记账门是SnapshotGateTokens=pageLen，不再使用interval。因此32×128=4096，`min(2048,4096)=2048`，块仍2048但依然逐块记录，不能声称快照减半。

本轮默认不改频率，不把F5收益计入预算。如果产品以后批准独立降频，新增独立record interval（命名、默认、回退先评审），与chunk参数解耦；定义恢复点相对边界、第一次检查点、完整尾块、last_len、draft状态和SSD CheckpointInterval各自语义。必须同时证明完整块chunk_tokens==2048、快照cachedLen差值符合新门控、恢复输出一致。不得以减少snapshot日志数量替代缓存正确性。

## 9. T0优先的验证与失败条件

**交接状态：下面的所有权/调度T0仍未实现、未运行。** 上一轮委派R1/T0时模型容量失败，未产生测试源码/通过收据；START JSON只是阶段声明。已有6+37项通过仅验证工具。下一AI应在新RUN创建下面的CPU测试并运行，不能把本设计或START当作验证通过。

以下为待授权执行的验证方案，本次未创建测试源文件、未编译、未运行。

1. **CPU所有权模型**：用不调用CUDA的模拟owner/deleter与有界slot队列，分别保存至少8个不同generation；逐份写入不同内容并验证旧hash不变、不可变owner释放仅一次、容量128MiB与2任务上限不可突破。覆盖“Data切片不得拥有pinned”的接口约束，不伪造GPU性能。
2. **CPU调度/故障模型**：用可控promise模拟producer/freeze/copy，强制多设备乱序、copy失败、enqueue失败、slot满、RecordRange异常、早退、abort、恢复替换和shutdown。验证未Ready不发布、cancel后不复用在途buffer、最终pending=0、无锁内join；不用GPU即可证伪生命周期设计。
3. **只读F2归属复核**：按correlation/device/bytes/时序核对第二边界10组4MiB，与2080→4160几何及后续2047压缩对应；没有唯一归属就维持未定位，不实施“删除copy”。
4. **静态/CPU频率复核**：检查base2048、interval32页时min仍2048；核对record gate仍一页，证明旧纯参数减半结论错误。若引入独立频率，先模拟cold/restored/tail/abort边界。
5. **经单独批准的CUDA短验证**：固定真实输入在测试目录的路径/大小/mtime/SHA、包与开关；每阶段最多约定轮数，只变一个变量，先T1可压缩则T1。16K检查四张target卡同窗口kernel逐秒、MEMCPY真实bytes、复制/事件与队列代际，回放缓存命中、abort后再请求、restore、页回收/flush；不要只看elapsed。
6. **最终100K一次**：所有短验证、内存硬上限、关停与回退先通过后才申请。每一整秒>=95%的窗口对齐方式、首尾非整秒、union kernel忙时间、目标四卡及视觉/解码边界事先固定；不达标写不达标并回T0/T1。

所有实际运行前先写并fsync actions：完整命令/cwd/分支SHA/build/log/GPU/env/输入清单/预计结果和停止条件；失败立刻保留stdout/stderr、退出码与资源收尾。构建只能在build新命名目录、SM75显式75、parallel30、单目录单构建，日志只进logs；输入只从测试读取，启用SSD缓存只在SSD。本文不构成这些动作的运行批准。

## 10. 仍需补齐的证据与实施前闸门

| 条目 | 必须补齐 | 完成前的限制 |
|---|---|---|
| target快照真实路径 | 每层CPU/CUDA、dtype/dims/strides/GetBytes、COPY耗时，关联本次包与请求边界 | 不宣称151MiB实测，不按76MiB/卡预分配target影子，不归因89API为target。 |
| F1等待拆账 | producer工作、8192B H2D等待、80片D2H API/DMA、CPU构造与发布分离 | 不承诺36.5→8ms或2ms，不相加嵌套时间。 |
| F2唯一归属 | 扩容对象/shape/容量/调用栈或同等直接关联，与4MiB×10一致 | 不删除copy，不改通用Data池，不写host竞技场自然消除CUDA malloc。 |
| GPU9与整机峰值 | staging、普通快照、影子、hidden、KV容量、allocator驻留、SSD包装与在途引用；max_batch8 | 无预算不启用异步；MAX_RECORDS不是总量上限。 |
| peer物理路径 | 映射、方向capability、force-staged、返回码、拓扑、实际传输 | 不把cudaMemcpyPeer字样等同硬件直传，不重复现有探测算收益。 |
| 冻结context接口 | Capture/Prefix/SavePrefetchContext全部实际使用字段的值对象清单、page引用lease | worker不读取裸context；接口未完整前F1b不开工。 |
| 正确性与并发 | token/proposal/KV回放、8请求队列预算、异常/abort/restore/flush/关停状态机 | 单请求成功不外推并发；未跑不报通过。 |
| 回退可执行性 | 独立开关实际存在、默认off、pending归零、已知旧包路径/SHA、SSD drain实际用时 | 不承诺5分钟完成；不把已有metadata开关当全部F1–F4回退。 |

完成本文只表示“修正了实施设计文档”。原生实现完成、CPU/静态验证通过、GPU时序正确、性能达到每秒门槛、生产验收是五个分别需要证据的状态。
