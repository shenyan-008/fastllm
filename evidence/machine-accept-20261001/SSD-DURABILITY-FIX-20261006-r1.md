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
