# 后台落盘所有权修复与集中压缩验收

目标：“SSD不应该影响缓存,不应该让用户干等”。默认SSD全程后台并行写入；GPU/RAM保持热缓存，RAM降级必须有实际持久化确认。

从c5e96da3的已证实缺口继续，只改5个必要产品文件：disk_prefix_cache.h/cpp给既有CommitResult增加一次性持久化完成回执，旧API和盘格式保持；qwen3_5.cpp声明模型端共享写状态；persistent.inc把Coordinator/pin预算等待放到既有writer，保留请求页引用和不可变snapshot，不因临时压力拒收；spill.inc复用页级LRU和引用保护，持久回执前保留RAM，搬运worker等待期间仍持有GPU页。未增加第二缓存/分配器。参考既有SGLang backup-before-demotion、vLLM store/load protection协议及已归档源码，不照搬其同步淘汰等待到请求路径。

“已受理≠已落盘”：storage回执只在既有COMMIT/索引成功或确实durable reuse后确认。失败回执不允许淘汰最后RAM副本；模型writer的真实失败保留snapshot/uncopied页/writer所有者并使drain失败。临时预算等待不再由2000ms后台超时变成丢点。

每个合法的、页对齐的预填snapshot都作为可恢复检查点提交，保持原chunk形状和多模态数值一致性守卫；不足一页/不满足可恢复状态几何的尾部不能冒充完整前缀检查点。全生命周期后台追写不是计算结束瞬间fsync，也不能保证断电保住在途数据。

跑前判定：T0可以无GPU执行真实存储COMMIT/reuse/failure回执和实际RAM淘汰函数，直接证明“未确认不能淘汰”；但不能覆盖CUDA KV、线性/DFlash tensor和并发传输。T1沿用8192页池、同一corpus/GPU5–9，一轮包括原27无损门、多模态/双并发、RAM满、同进程SSD读回→B回收GPU→A的SSD来源RAM回填→热命中。128MiB host准入与2MiB copy pin故意前移临时压力，不打满物理内存/显存；无人工等预热或never。旧16K及补验额度都已用完，本轮不再16K、147456/256000。

只构建一次，严格cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..、make -j36 fastllm_tools；通过后CPU探针与一次新T1集中执行。每个run目录只用一次，日志*.log.txt。

本轮开跑前窗口X=Y，未测新Y；旧库16K3.940→0.000采样、CUDA无活动0.107秒与无kernel0.356秒不能代表此新库性能。目标整体仍待新证据，不能把代码修改或旧门禁当成交付。

## 构建与T0

产品70219541，主库SHA256d80822d2828a675afa972a223d20d9bdefd77d2d896087fe0d59c585f9b334c7。唯一产品构建SM75/-j36通过，Built target，error:0。新增CPU探针第一次编译未指定CMake里已有的conda SQLite include路径，报sqlite3.h缺失，未执行探针；保留失败编译日志和r1目录。r2使用现有CMakeCache的SQLite路径编译，未改产品、未重建产品库。

CPU实际COMMIT成功、durable reuse、受理后失败回执和真实RAM淘汰保护探针通过：未ack及failed页不能淘汰，只有已durable副本可淘汰，回执仅在后台且durable root已可见后发生。生成的fragment逐字来自当前spill.inc，SHA记录保留，非另写一套淘汰逻辑。既有页引用所有权及启动合同同时通过。

新增T1使用同一轮原无损矩阵和临时预算压力，附加同进程SSD来源RAM回填/再热命中门；保留所有原门，不放宽任何门限。一次新目录unify-matrix-20261006-r8-durable-backup，压缩8192；不等待人工预热。

## r8实机：31/33，重启两门失败

原off/on 512-token IDs及repeat一致，logits最大差0；GPU→RAM20096页，RAM淘汰8448页；同进程SSD回读后1520页SSD来源RAM真实回填，disk-revisit-A=0.306801秒、disk-hot-A=0.262463秒，均4736/4842命中且输出相同。drain durable=12 reused=6 failed=0，admitted=terminal=18。独立磁盘审计通过。

restart_reused=false、restart_ids_equal=false，不能交付。首请求cached=0，输出[100669]，与off/on [100669,1710]不同；重启热请求4736命中但仍输出[100669]。重启日志证明第一条启动hint先读完，第二条读取延续到首请求开始后；启动hints按提交先后、没有记录后续热命中，所以用户最后访问A，但后台先预取了B。首请求计算过程中后台GPUpromotion2688页同时发生。不能凭此单独断言最终数值根因或盲加stream fence。

继续修已明确的生命周期/时序缺口：热命中以轻量任务进入既有writer，按请求时间更新既有hint元数据，后台预取最近使用前缀；GPUpromotion复用model.forwardLocker以try_lock只在安全计算间隙执行，忙则保留已读RAM而不等；完成回执捕获线性/DFlash快照至实际durable，失败保留到既有spill所有者集合。再次压缩用于真实失败后的最小修复验证，不重复旧run或16K。

## r8后的最小修复

r8失败与完整磁盘审计已提交4a19717a，不重跑旧目录。模型端新增热命中轻量hint任务复用已有4个writer，并以请求实际wall_ns排序现有restart-prefix-v1元数据，避免旧写入晚提交盖过最近使用A。既有forwardLocker以try_lock保护后台GPU promotion，计算忙时仍完成CPU/RAM后台读盘，不在request等SSD；未盲加restore fence。

静态复核同时补齐快照所有权：之前只把page状态留到回执，线性/DFlash snapshot可能先从主缓存退出。现在真实存储回执闭包持有snapshot及ExportState；失败保留到原spill所有者集合。T0直接执行同一FinishSpillWrite验证受理后失败时实际owner字节仍在。此处仅增加所有权，未变计算/盘格式。

由于r8已有真实重启失败，此次再构建/新压缩run用于修正失败，而非无理由重复已通过测试。仍不16K。跑前T0/T1范围及所有原门保持，33门集中验证。未达到严格0影响证明；旧16K窗口不冒充新库，本轮X=Y。

## r9：真实无损失败，停止重启

85761bb5构建r2通过，SHAa78969d65de1557b6d3663dcea555a7e08a47a4466fc139d4e625f252f1c2beb。辅助CPU探针r3缺include/blocks路径，r4产品片段全局namespace与forward声明冲突；日志和目录保留。r5按CMake实际include且置于fastllm命名空间通过，真实owner保活验证通过，GPU矩阵r9随即启动。其间收到用户“只需要快速验收，256K我做”，不跑256K或额外16K。r3产品构建是误判CPU探针状态后启动的无改动no-op，Built target，hash不变，没有新产品变更。

r9在off/on质量门失败后自动停止：512输出/重复不等，logits最大差超过原0.02门；不能交付。on实际quality-cold7.504秒/quality-repeat4.953秒；disk-revisit-A只命中2048且输出[100669]，不是r8的4736正常回填。完整磁盘审计仍通过，不能按磁盘文件损坏猜测。

针对已明确代码问题一起修：Capture注册持久状态时普通文本用了canonical额外键，而真实PagedCacheManager文本Query/Record使用nullptr，因此RAM状态关联失败；改用真实页池同一键。后台GPUpromotion不仅须避开forward，还须try-lock现有dictLocker确认无活请求，防止计算块之间插入整段GPU缓存。最后，actor回执不再持有和释放CUDA snapshot/ExportState，已有存储PrepJob本就拥有完整packed linear/DFlash/KV；失败保留该实际storage作业。避免CUDA tensor在SSD actor线程异步销毁。r10仍同33门压力矩阵，无放宽、无人工等盘。

当前明确不能保证整体目标完成；本轮没有新16K窗口，X=Y。已发生两次产品验证失败并逐次汇报，不随机重跑，只有本段直接对应的最小修复后才新目录验收。

## r10及时停止与自锁修正

原off阶段已完成，on加载期间静态复核发现PreserveBeforeDropLocked重取result.mutex，而PruneFinishedHead调用它时已经持有同一非递归锁。此为本AI新增失败保留的错误，不是硬件或用户问题。按日志里phase PID并用指定ps命令确认活进程后，仅SIGTERM自有on worker173606；保留r10现场，未等完整timeout。

修正为调用方把已经观测到的terminal失败作为bool参数传给统一保护入口，不再重取锁；Prune、Reap与Enqueue三个调用点分别传递实际失败结果，成功与失败都保留既有流水线语义。这一错误会影响最快验收，明确向用户汇报。新的CPU实际COMMIT/reuse/failure探针通过后才再启动8192；不跑用户明确自行负责的256K或16K。

## 最新构建与快速验收边界

9af7cb1d再次构建SM75/-j36通过，主库d4aa5cccda981b1ea2ada4d4b1390cbc740d3b674c51079bf8ac252d5b663c4c。CPU probe r6实际COMMIT/reuse/failure、RAM保护、owner生命周期通过，现有startup合同通过。r10按记录PID主动SIGTERM终止，verdict保留phase on退出-15与off已完成；磁盘审计通过，不能当产品通过。

用户最新要求“只需要做快速验收，256K我做”。本轮只启动一个新8192 run r11，并继续原33门；不16K，不256K，不147456，不主动扩大scope。r11产品HEAD9af7cb1d，manifest库SHA与当前构建匹配。无新的性能窗口结论；X=Y。

辅助CPU探针的r3/r4编译错误均属于本AI的include与namespace设置失误，未执行case；r5已修正通过。此前错误声称probe仍未通过、随即进行了产品no-op构建r3，已向用户纠正；实际GPU r9当时已启动。所有失败编译/被终止run资产保留。后续只收取r11 verdict和同一缓存独立审计，不能把r8/r9失败或旧16K替换成新版通过。

## r11快速验收完成

9af7cb1d最终库d4aa5cccda981b1ea2ada4d4b1390cbc740d3b674c51079bf8ac252d5b663c4c：33/33通过、logits差0、SSD来源1510页真实回填、RAM淘汰8448页、重启首请求0.387581秒且4736命中、drain零失败、独立磁盘审计通过。详见SSD-DURABILITY-QUICK-20261006-r11.md。按用户新要求仅快速验收，256K用户做；不以采样0.000或33门宣称绝对零影响/断电在途不丢。
