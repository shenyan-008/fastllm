> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 同步发布身份视图（历史阶段与后续直读实测）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

基线 f948e5b7（线上代码 a90ac85a），隔离目录 fastllm-b21-adoption-view-20261019。旧的身份模板、extraKey 借用两个实验均保留在各自分支，本候选不包含它们。

只消除直接 SSD→L1 发布中 adoptions 对 const identities 的重复深拷贝。新增小型 L1AdoptionView，在同步 CommitL1BatchView 内使用；原 L1Adoption 的布局与既有入口不变，两入口共用原提交算法。expected 完整性/重复身份/重复owner/lease 校验、16分片准备、单锁原子发布、异常回滚、record 的 owning 身份和事件不变。视图不保留到 ledger。

实机前判定：该改动能以实际发布函数和实际 ledger 的无 GPU T0 提前复现，必须先一次联合验证。组合原 owned API 语义、view 全套语义、null view 原子拒绝、源身份释放/修改后 ledger owning 身份及事件存活、纯文本和多模态发布/回滚；短/中/122880token 规模交错配对检查完整发布 wall/CPU/peakRSS。测试元数据字段近似生产 CanonicalKey 平均1241.2B；不是整机速度或全局零退化证明。

证据/计划：logs/b21-adoption-view-20261019T0016；输入：测试/b21-adoption-view-20261019-r1/manifest.json。当前未测，不能宣称收益。成功后按用户持续授权后台 SM75/-j36 构建、部署一次、监控并通知实际请求；失败立即报告，不自动回退或循环重试。

## 联合 T0 已通过，准备生产构建

代码10f167b2。一次37个CPU子进程，原owned ledger语义、candidate owned语义、candidate view全套语义与null/owning lifetime检查均通过；两侧实际发布函数各20项纯文本/多模态控制通过。四种形状各4组交错配对，没有所测完整wall/CPU/peakRSS增加。

短文本完整发布0.965→0.786ms；中16页15.583→12.272ms。960页×128manager、122880token纯文本完整发布805.189→556.782ms（-248.407ms），CPU2212.999→1965.686ms，peakRSS1144356→964934KiB（-179422KiB）；adopt214.723→30.394ms，commit330.881→343.841ms（+12.960ms，已含在整体收益中，不隐藏）。多模态完整876.350→603.178ms，CPU2459.278→2203.539ms、peakRSS1244974→1044812KiB。

这些是实际发布函数+ledger的CPU适配器结果，不能直接叠加到线上19728.365tokens/s或宣称20K达成，prefill/decode/GPU/并发写盘尚无本轮全模型证据。原始JOINT-RESULT.json和所有stdout/stderr、预先输入hash在本run。

构建前git submodule status因external两个测试gitlink没有.gitmodules映射退出128，已停止该检查并报告；实际CMake fastllm_tools、PY_API=OFF不使用这些外部测试或pybind子模块，未运行update/init或下载。改为核对CMake实际依赖再进行独立source tree构建。


## 2026-10-19 后续实际验收与当前保留决策

构建代码10f167b2，生产独立构建目录build/request-observability-adoption-view-20261019；库491f619314dc10ea011d19f83d7c61ec8a8ff0e15d8cdf49b1ef3f64b23bbbee已安装标准tools/ftllm路径，inode131759047，服务481968，监控486412（2秒，3600秒，始于UTC16:27:39）。后台SM75/-j36构建成功，error0，compiler峰69（nvcc及子进程重复层级计数，不代表69并行job）。

用户实际请求5bf201267ec24dc490b3b102a3b5c2e6：input124734，SSD→L1有效复用122880，miss1854，status=ok、output250。总恢复6311.238ms、19470.032tokens/s；20K需≤6144ms，差167.238ms，未达标。读取2733.016、导入3576.081、发布1670.770ms，adopt325.543ms；上版6228.595ms/19728.365tokens/s，读取2335.043、导入3891.498、发布2027.633、adopt564.725ms。相同恢复规模/载荷字节，完整prompt不同：总+82.643、read+397.973、import−315.417、publish−356.863、adopt−239.182ms；不把局部收益称整体达标。

恢复宽包围的进程physical reads为3406733312B，上版98304B；NVMe3406876672B（设备与分区同一I/O不得相加）。本次大量物理SSD读取，上版近乎页缓存；不是等冷热A/B，不能把82.643ms全部归因于代码。原始read_profile.disk_ns含分配/初始化等调用区间，不等于纯pread等待；extract_ms含查找、复制和SHA，不是纯SHA；后续归因必须按真实源码边界。

部署控制器因/proc stat的带空格comm解析失败，native已经启动一次但monitor未接；第一次monitor复制了旧RAW绝对路径且依赖缺失predeploy边界文件而退出。失败原文保留，修正新monitor-attached.py后仅挂接同一native，未第二次启停。监控从实际挂接边界开始，启动采样缺口不回填。ready收据、失败记录、实际请求证据均在logs/b21-adoption-view-deploy-20261019T0018。不得再运行该目录原deploy_once.py，避免重复部署。

三个19728回退tag均解引用到f948e5b7，99bd5a4b旧库copy和原inode均已SHA验证保留。用户询问是否回退后选择“继续”：保留发布候选继续读取优化，无自动回退。实际请求证据路径是logs/b21-adoption-view-deploy-20261019T0018/adoption-view-request-1-result.json，上一回复误链至T0目录，此处更正。当前分支不含原目录1553a6d4身份模板实验或262f0a78借extraKey实验。


## 2026-10-19 当前实现与验收范围更正

本文“候选未部署/暂不部署”为对应阶段历史。用户随后明确还原10f167b2/005f059a，已构建部署；进一步加入d380bf35显式O_DIRECT。用户真实物理直读为18273.477tokens/s，未达20K、全局无退化未证明。preadv少拷贝本身不是O_DIRECT；历史内存残差约13–17KiB仍保留，不因直读成功将其改写为零成本。完整后续见当前状态、物理直读文档和留痕台账。
