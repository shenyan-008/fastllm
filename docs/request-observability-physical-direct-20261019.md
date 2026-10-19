# B21 物理 SSD 直读模式（2026-10-19）

用户要求重启以进行真实物理 SSD 直读实测，实际推理只能由用户发起。本分支从 ddbeb644 追加显式模式，保留10f167b2发布身份借用与005f059a载荷少拷贝优化。历史19728.365及本次22690.640tokens/s均主要由系统页缓存供数，不能计为物理SSD20K验收；不改原始事件，不把热/混合结果冒充直读。

`FASTLLM_PREFIX_CACHE_DIRECT_IO=1` 在进程启动时生效，默认关闭。v4记录读取以O_RDONLY|O_CLOEXEC|O_DIRECT打开文件，按4096对齐偏移、长度和缓冲区地址。128字节记录头向外对齐读取；完整物理记录读取后在同一拥有内存的string内整理payload，头、长度、对齐尾、记录/对象摘要验证保持。支持EOF和对齐部分读取、EINTR重试；不支持或IO错误直接失败，绝不回落到buffered读取。文件格式、写入、线程数、H2D和发布事务不改；SQLite/catalog及控制日志扫描仍按既有实现，不宣称所有文件访问均为direct。

原始cache_read_profile新增io_mode=direct|buffered、direct_read_calls、direct_read_bytes，字节计数来自成功direct pread返回值；不是有效payload大小。启动原始日志打印英文O_DIRECT模式和buffered fallback disabled。user投影不新增独立统计。新进程初次L3恢复才是本轮物理验收对象；后续L1或内部记录复用不能再计物理恢复成绩，不为测试清全系统页缓存。

## 已完成的提前验证

同一批CPU控制仅执行一次，实际生产源码函数抽取进入探针，old/default/direct逐字节和错误码对照通过：110项记录控制、36项逻辑区间控制；包括短header/payload/padding、坏magic/header CRC/payload/digest/长度/flags、EINTR、部分读、EIO、EINVAL、open失败、越界和FD回收。wrapper读取F_GETFL验证真实O_DIRECT及所有pread地址/偏移/长度对齐，unsupported注入验证不buffered fallback。先普通读热化1MiB测试文件，再direct读取时/proc/self/io实增1056768B，对应完整记录1052672B，含额外4096B头区间读；证明已在页缓存内的文件也走物理路径。测试文件与生产SSD目录同st_dev=66305。该结果不是GPU、全store性能或物理20K证明。

原始证据：/mnt/nvme/LLM/0925/logs/b21-physical-direct-preparation-20261019T084940803083/CPU-RESULT.json、CPU-INPUT-MANIFEST.json和CPU-CONTROLS.stdout.log/stderr.log。输入只读来自测试/b21-read-mincopy-20261019-r1/record-inputs.json及其16个record文件，路径/大小/mtime/SHA预先冻结。

可重放探针树：build/host-probes/b21-direct-io-20261019-r1。record_baseline.inc从ddbeb644中V4ReadRange到“记录级读缓存”注释前抽取，record_direct.inc从本分支“Physical SSD test mode”注释到同一结束标记抽取；生成片段和CMakeLists保留于该build目录，test/api/ssd_record_read_direct_t0.cpp为提交的控制源码。CMake显式SM75、make -j36 record_direct_controls，构建/控制均由后台run_cpu_controls_once.py执行；构建error0。不重复本批控制，不启动代理推理请求。

## 部署与验收边界

在以上CPU控制通过后，后台构建fastllm_tools（SM75/-j36），保存并移走运行库后安装；停当前空闲自有服务一次，保留原启动参数，仅增加FASTLLM_PREFIX_CACHE_DIRECT_IO=1，启动一次并开每2秒/3600秒监控，等待用户请求。必须核对环境、英文启动直读声明、实际库SHA/inode、8080归属、KV818688、raw无ANSI和监控新鲜度；ready只读GET /v1/models，不代发生成或性能请求。

用户请求后，以native完整恢复tokens/total_ms计速度，20K门槛保持。必须同时核对L3→L1、io_mode=direct、实际direct_read_bytes/calls及进程read_bytes和设备扇区；无对应证据不宣布物理验收。只复用唯一记录的内部去重机制，不强制重复读已验证记录制造IO。直读失败、启动失败或未达20K均如实报告并停下，不自动回退/重启/调参。当前运行候选67913/894a3182在生产构建和部署前保持原样。

准备期间两次脚本错误已留档：先前初始化入口定位错误在写源码之前停止；更早未相关部署错误按各自原始日志保留。本阶段只有源码和CPU记录验证，尚无新生产直读实测结果。


## 2026-10-19 09:09 +08 显式物理直读已部署，等待用户请求

用户要求“立刻马上重启，必须是直读测试”。保留10f167b2/005f059a，新增d380bf35 opt-in FASTLLM_PREFIX_CACHE_DIRECT_IO=1：v4记录O_DIRECT，4096对齐，遇错不回落buffered，摘要/格式不变。一次CPU批次110记录控制+36区间控制通过；实际FD标志/对齐/不回落/热文件物理读均核验。仅文件级探针，无GPU或模型推理测试；证据见下述run CPU-RESULT.json。

后台SM75/-j36生产构建通过，error0；只重编一个单元，编译器峰值1，不全量重编制造线程数。运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc，库85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1。旧候选894a3182已cp验SHA并mv保inode，确认用户请求空闲后旧服务67913停止一次，新服务110577启动一次；监控110595每2秒、3600秒。8080 PID归属、/v1/models200、加载库SHA/inode、KV818688、raw/server无ANSI及环境/直读启动声明核验通过。代理推理请求0，未清页缓存，未GPU复位/重启，未自行回退。

物理20K未验收：历史19728.365及22690.640属于热/混合诊断，不能冒充物理盘速度。待用户初次L3请求后核对io_mode=direct、direct_read_calls/bytes、进程物理read_bytes与NVMe扇区，再按native完整恢复tokens/total_ms评判；不代发或自动重复测试。

本轮原始证据logs/b21-physical-direct-preparation-20261019T084940803083/（CPU/BUILD-RESULT.json、deployment-command.json、ready-loaded-service.json、raw.log、resource-samples.jsonl），实现和复验范围见本页。源码runtime提交与后续docs-only HEAD须区分。
