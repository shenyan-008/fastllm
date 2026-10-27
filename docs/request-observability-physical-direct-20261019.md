> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# B21 物理 SSD 直读模式（2026-10-19）

> 最新状态与留痕目录：[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)；[request-observability-actions-ledger-20261019.md](request-observability-actions-ledger-20261019.md)。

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

准备期间两次脚本错误已留档：先前初始化入口定位错误在写源码之前停止；更早未相关部署错误按各自原始日志保留。上述为生产部署前时点；后续部署和首条用户物理直读结果见本页末节。


## 2026-10-19 09:09 +08 显式物理直读已部署，等待用户请求

用户要求“立刻马上重启，必须是直读测试”。保留10f167b2/005f059a，新增d380bf35 opt-in FASTLLM_PREFIX_CACHE_DIRECT_IO=1：v4记录O_DIRECT，4096对齐，遇错不回落buffered，摘要/格式不变。一次CPU批次110记录控制+36区间控制通过；实际FD标志/对齐/不回落/热文件物理读均核验。仅文件级探针，无GPU或模型推理测试；证据见下述run CPU-RESULT.json。

后台SM75/-j36生产构建通过，error0；只重编一个单元，编译器峰值1，不全量重编制造线程数。运行时代码d380bf35fde1ea5e535041161ec2f731ea437adc，库85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1。旧候选894a3182已cp验SHA并mv保inode，确认用户请求空闲后旧服务67913停止一次，新服务110577启动一次；监控110595每2秒、3600秒。8080 PID归属、/v1/models200、加载库SHA/inode、KV818688、raw/server无ANSI及环境/直读启动声明核验通过。代理推理请求0，未清页缓存，未GPU复位/重启，未自行回退。

物理20K未验收：历史19728.365及22690.640属于热/混合诊断，不能冒充物理盘速度。待用户初次L3请求后核对io_mode=direct、direct_read_calls/bytes、进程物理read_bytes与NVMe扇区，再按native完整恢复tokens/total_ms评判；不代发或自动重复测试。

本轮原始证据logs/b21-physical-direct-preparation-20261019T084940803083/（CPU/BUILD-RESULT.json、deployment-command.json、ready-loaded-service.json、raw.log、resource-samples.jsonl），实现和复验范围见本页。源码runtime提交与后续docs-only HEAD须区分。


## 2026-10-19 09:11 +08 首条真实物理直读用户实测与验证边界

请求a3b171edef4b4060a1661f481a700d33：d380bf35/库85b6b417，L3→L1复用124928token，payload4237409515B；status=ok，输出206token。native restore_tokens_s=18273.477，总恢复6836.575ms（read3072.102/import3762.212）。20K需≤6246.400ms，仍需减590.175ms，未达标。

实际io_mode=direct、direct_read_calls=1262、direct_read_bytes=4800638976B。lookup开始至cache_result的2秒监控宽包围中，进程read_bytes与NVMe扇区增量也均为4800638976B，三方精确一致；包含记录头/打包/对齐字节，非只算payload。运行时源码、库SHA/inode、实际direct环境均已核验。首次有相应O_DIRECT和物理盘证据，历史19.7K/22.69K缓存供数成绩不计物理验收。

有效结论范围：物理直读测量真实、记录级字节/错误回归通过、用户请求成功。没有同条件完整物理A/B，不能据此保证两项优化的净收益，更不能保证预填充、解码、并发、写盘、长期内存和全模型输出均无退化。direct对齐分支需要在string内整理数据，可能增加CPU开销；buffered默认路径的字节/错误一致不等于性能全项已测。保留此候选用于版本控制，不等于全局性能验收通过。未代发推理/性能测试，未启停、回退或调整其他变量。

本请求原始证据logs/b21-physical-direct-preparation-20261019T084940803083/user-request-1-result.json、user-request-1-events.jsonl、raw.log、resource-samples.jsonl。所有本轮运行文件、CPU生成片段/构建配方和经验已冻结当前完整字节前缀快照，二进制保留原inode/副本并记录SHA；Git跟踪完整[证据清单](request-observability-physical-direct-evidence-20261019.json)，原始文件不删改。10f167b2/005f059a/d380bf35的源码与测试已提交，此阶段仅提交实测、边界和回退留档。


## 日常部署默认缓存、开发测试显式直读（用户2026-10-19澄清）

默认必须允许系统页缓存。C++读取开关仅在环境变量精确为1时启用O_DIRECT，未设置或0均关闭；不会因为没有手写=0而自动变成1。日常部署入口无参数会明确写FASTLLM_PREFIX_CACHE_DIRECT_IO=0并覆盖外部遗留1；只有用户明确加--direct-io用于开发物理SSD性能测试才设1。原先给出的=1命令为特定直读测试配置，不是生产默认。Linux页缓存提升日常速度是允许的，缓存未命中仍读SSD；物理直读验收和含页缓存的实机指标分开记录。

本次只修改用户自行部署入口、模板和文档，参数选择/语法检查通过；没有修改C++/库、构建、重启、热切换或运行推理。开关启动时读取；运行中的服务若曾显式=1启动，仍保持原模式，直到用户自行按所需配置重启。此前实测/运行日志不改写。
