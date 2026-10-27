> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

# 活跃请求停滞诊断：实施与验收（2026-10-21）

记录时间：2026-10-20T23:40:41.863675+00:00。

## 用户授权与固定边界

用户明确“立刻马上开始修复，然后在构建文件夹先的新文件夹下重新构建并且实测”。本轮在feat/inference-per-second-status-20261020继续，master5aeae878不动。当前生产8080、PID8958/8959、新版库d28cc597及生产SSD20261020全部保护。允许本次GPU5–9独立短验收，不据历史授权代发生产长请求或替换生产服务。

构建根build/debug-evidence-stall-20261021-r1，证据logs/debug-evidence-stall-20261021-r1，测试18081，专用SSD/debug-evidence-stall-20261021-r1。两请求最多8192输入tokens、16输出tokens、90秒/请求，启动上限240秒；不重跑长定位。

## 要修复的明确缺口

旧版已修断连后假处理中，但活跃请求真正长等待时只见每秒无进度/资源，不能保证知道操作与等待对象。旧版心跳provider查询或reporter锁可能自身堵住，故在相同线程增加更多print无用。不能用“完整保存现有输出”宣称完整采集所有必要事实。

## 一次完整实施

- 原生独立try-lock诊断registry与真实operation/resource/tid/start/end，真实关键锁/任务等待点RAII标记；读端不借用ResponseContext、不拿模型/cache/status锁。
- 原生entry backtrace按同代次/operation/resource/tid首次有界采集并保留原采样时间和栈范围；明确它不是卡住当下的完整原生栈。
- Python独立watchdog不依赖reporter/provider锁，记录无进展、清理请求等待、Python线程栈、/proc线程等待信息、模块映射和权限/采集失败；写日志专用目录并fsync，诊断条数/字节有界。
- default off不启用请求诊断，不添加startup/空闲请求采集，不改user数值/语言/缓存匹配规则，不加GPU同步。

## 提前复现判定与联合验收

CPU可以提前复现：真实mutex等待、provider阻塞、finish等待、sink不可用、进度恢复、代次复用和观察者注销。完整native+Python实现后一次联合gate，失败留痕后只定向修正受影响项。先CPU，再fresh SM75/-j36 build，再一次GPU5–9 T1联合normal image完成与另一image客户端取消，验证真实栈/等待证据与终态后无心跳，不制造真实GPU死锁。

已有测试素材prompt.txt严格UTF8解码失败，实际GB18030，原失败保留；用strict GB18030前8物理行并记录全文件/实际输入SHA，不使用替换字符。模型/图片tokenizer仅CPU输入核对，正式请求来源仍测试目录。

当前状态：native/Python/运行协议三代理并行实现准备；无本轮GPU服务/请求启动，尚未联合验收或生产构建。不可宣称卡顿根因已修或实机通过。


## 2026-10-21 活跃请求停滞诊断：CPU阶段完成

已完整接入独立native try-lock诊断registry、真实operation/resource/tid/start/end、64KiB ABI及独立Python watchdog。普通status/reporting/logger阻塞仍可直接fsync诊断sidecar；实际等待线程优先于128线程上限，记录当前Python栈、/proc线程等待与maps原始证据。默认off/user不启用诊断，debug仅活跃请求启用。

联合CPU/T0：140项，0失败、0错误、1跳过（源码树无原生库的NativeContextLengthTest）；新native真实mutex和18项独立watchdog均通过。原始证据logs/debug-evidence-stall-20261021-r1/joint-r1/RESULT.json。尚未构建或GPU验收，不能宣称卡顿根因已修。

限制：native入口栈8帧/最多16类，可能由早期标签耗尽，明确标记label_budget_exhausted；入口栈不是当前native用户态栈。TP/L2部分后台线程未关联request operation，依赖有界进程线程证据。系统UTC同步未核验，时钟来自实际OS，不承诺外部绝对时间100%准确。

下一步新build/debug-evidence-stall-20261021-r1/production，SM75/-j36并启用离线行号符号；冻结commit后不得动源，构建后一次GPU5–9隔离T1（18081，最多两请求）。生产8958/8959、8080与原build/cache不动，master保持5aeae878；57项历史删除不暂存。


## 2026-10-21 fresh构建阶段完成（GPU实测进行中）

源代码冻结9bb1d7dcc22f7bea58c3a1cab46fb01b23290858。全新build/debug-evidence-stall-20261021-r1/production配置/编译exit0，SM75/-j36，实际编译进程峰值68（含nvcc及其子编译器），error:0；[100%] Built target fastllm_tools。库SHA256 4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0。静态核对sm75-only、依赖、5个观测ABI、.debug_line/-g1、101个Python拷贝和manifest全部通过。构建收据logs/debug-evidence-stall-20261021-r1/build-artifact/ARTIFACT-RESULT.json。

当前启动既定GPU5–9一次两请求T1，端口18081、专用SSD，1秒诊断阈值仅用于自然图像阶段留证；同时做新库定向CPU/真实raw回放，尚未宣称实机成功。生产8958/8959与8080仍保护，不替换。全部完成后才保存最终文档提交，避免构建冻结HEAD漂移。


## 2026-10-21 一次T1原门禁失败与定向修复（不得抹去）

唯一一次GPU5–9/18081实测已完成并收尾：normal1720in/16out，HTTP200/DONE，5.295s；另图role后1.001063473s断连，API终态cancelled。原runtime/RUNTIME-RESULT.json保持passed=false/exit1，不改写不重跑。精确失败为API取消终态后1.033599014s的source=native progress，随后abort_requested原生cleanup/native_closed；两API均唯一终态，终态后Python callback/progress/request_status为0。此为仍在执行的原生forward有限收尾，不是持续Python假处理中；debug必须保留。

实际发现user显示缺陷：UserTerminalView完成时pop请求状态，晚到同publicID的原生prefill_summary/prefill_speed/native_first_token会重新建立状态，显示‘完成’后的活动。正在仅修user终态tombstone，用本次真实raw en/zh CPU回放验收；不删debug，不为了修纯显示重复GPU。全部native与watchdog源码保持9bb1d7dc。

诊断内容门禁实际通过：3份约388–400KB真实JSON，native_forward/vision_encode及API条件等待、真实TID/resource/elapsed、Python当前帧和/proc权限错误完整；运行线程优先采集。addr2line解析入口到EncodeVisualItems/Prepare/FetchResponseTokensBatch。kernel_stack均errno13，190–195任务仅取128，不能宣称完整当前原生栈或证明死锁根因。

收尾保护核对通过：自有56080/56079已结束，GPU5–9空闲，生产8958/8959、8080及库映射未变，生产SSD未动。24个5秒样本峰RSS约9.35GiB、最小HostAvailable约26.66GiB；不代表内存泄漏长期验收。失败、原始日志、独立重分类和语义审查均保留在logs/debug-evidence-stall-20261021-r1/runtime与native。


## 2026-10-21 最终user修正、独立新包与生产部署授权

本轮代码：native9bb1d7dc；user61b70c2d。user终态后不再被原生有限收尾激活（保留最多4096近期public owner，错误保留、新owner复用handle正常）。新identity hook已修尾部空白解析；原61项定向gate的3个失败/1skip保留，2个失败方法+真实完整raw+原生raw探针4项定向复核0失败0错误0skip，不重复全部CPU/GPU。真实raw修前en/zh各3条终态后活动→修后0，原debug/raw/off逐字节一致。

最终完整包build/debug-evidence-stall-20261021-r2，复用本轮fresh SM75/-j36已构建实测的原生.so4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0，只刷新纯Python user投影。新manifest分别记录native9bb1d7dc/Python61b70c2d，原build_info保留9bb来源。101个Python/5ABI/原r1前后哈希通过；r2实际CLI en/zh/debug及独立ABI再验exit0，未为纯显示重复C++编译或GPU请求。包装收据logs/packaging-r2/PACKAGE-RESULT.json，r2-validation/RESULT.json。

用户最新明确“那么就立刻马上部署等待我的实测复现”：现授权本轮一次替换生产8080/GPU0–4，保留SSD/20261020，中文user+完整debug+15s独立诊断sink，并5s后台监控30分钟；不代发模型请求、不自动重启。旧的“生产8958/8959保护不替换”边界由本次明确授权覆盖。当前由deployment_receipt代理按身份核对、fsync、正常SIGINT/有界TERM、一次启动和240s ready门限执行，尚未报告部署成功。

历史几十分钟GPU零负载根因未证实，此次交付为证据能力和user终态显示修复；3份实机诊断来自正常请求，kernel_stack权限错误与128线程上限如实保留。不得把原T1 gate改成passed或宣称原死锁已根治。


## 2026-10-21 最终部署收据（当前）

用户最后明确要求立刻部署等待自己复现。00:16:24UTC对旧8958正常SIGINT，约1.7秒退出，无TERM；端口清空后00:16:25.991UTC一次启动r2。新API71839、中文user进程71840，8080 ready；实际maps路径/inode/SHA、manifest、101Python、CUDA_VISIBLE_DEVICES/PSTATE0–4、8080 metrics、NUMA/FT_THREADS未设置、SSD/20261020与原生产参数均核对。没有8192测试上下文限制，未清缓存。

库SHA256：4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0；native提交9bb1d7dcc22f7bea58c3a1cab46fb01b23290858，Python61b70c2d77fca6be163d1b4a046a24ca0ede3031。r2是独立完整包，原生库来自本轮fresh SM75/-j36构建，纯Python显示修正后复用同一库，不伪称二次全编译。原r1/所有失败记录保留。

新生产日志：/mnt/nvme/LLM/0925/logs/user-deploy-stalldiag-20261021T001624289280363Z。server.log/raw.log完整原始debug，user.log中文投影，diagnostics/request-*.json与events.jsonl为独立fsync现场证据，报障需整目录保留。FASTLLM_DIAGNOSTIC_STALL_SECONDS=15，sink真实进程env已核对。生产模型请求代发0，等待用户复现。后台monitor74364每5秒采样30分钟，UTC00:18:12起至00:48:12左右，届时只退出监控，服务debug与请求诊断继续。

完整ready收据：本run/READY-RECEIPT.json、ROOT-READY-REVIEW.json，以及阶段PRODUCTION-READY-r2.json。monitor/LAUNCH-RECEIPT.json与原始资源/事件采样。

验收分层：联合CPU/T0为140项0失败0错误1源码缺库skip；新包两原测试2/2关闭该skip。真实GPU5–9一次两请求完成/取消且抓3份诊断，原粗门禁因native有限收尾progress为false，原结果不改写。发现并修user取消后3条活动复活，最初61项3失败1skip保留，身份hook尾空白解析已修，4项定向0失败0错误0skip（含真实full raw和实际native probe）。最终r2真实CLI en/zh/debug与独立ABI exit0，raw/server字节一致，终态后user活动0，实机新增GPU请求0。

限制：历史长卡顿根因未证实；3快照来自正常请求，入口栈不是当前native用户态栈，kernel_stack读权限错误、128线程/字节和配额边界均真实记录。不能宣称所有死锁已修、无内存泄漏，或以后永不需要复现。每次新修复仍需遵守受控T0/T1。


## 2026-10-21 08:30 生产卡死已实证，当前只读定位

用户报告100↔0及再次空转。原先普通波动不能作为结论：长请求4ff41079的37064新token预填充74.09s，18个完整块累计37.90s、块间空档33.26s。随后21530545...b1216于约08:26:52停在104448/135876，至08:29:53仍不推进，GPU全0，原生forward线程75651约100%单核CPU。独立诊断08:27:07/22/38真实保存3份no_confirmed_progress：native_forward持forwardLocker，后台ssd_export_worker和API条件等待；入口栈不能作当前PC。原日志/快照完整保留本production run。

旧新prefix log debug与checkpoint interval256同值，不能归因新开启debug。98304token恢复逐页日志196607条、diag1252.934ms实存，但不等于33s完整根因；同期Capture累计466.9ms，候选区间为Capture之前同步snapshot D2H/旧对象释放以及全前缀Record。新增诊断热路径性能影响尚未做A/B，不宣称无回退。

监控已记录但实时告警没有及时覆盖当前故障，正在核对raw积压与CPU忙GPU闲规则漏报，不能再声称30分钟监控自动等于AI实时定位。perf_event_paranoid=4，当前无sudo免密，gdb/eu-stack缺失；不改变系统权限或擅自暂停服务。已准备一条2秒99Hz当前CPU线程perf命令，等用户在自己终端执行以取得真实热点；不需重发请求。当前没有改源码、配置、重启、回退、清缓存或代发模型请求。


## 2026-10-21 真实空转：缓存账本性能悬崖已T0复现，修复进行中

当前生产71839未重启，实际卡住线程75651仍保留。21530545...b1216最后推进08:26:52.819到104448/135876；API08:29:59取消后native未返回，后续请求queued。独立3快照已保存，但只是入口栈，不能代替当前PC。当前perf采样普通权限被perf_event_paranoid4禁止，sudo免密检查要求密码；已给用户2秒99Hz采样命令，用户选择会执行但尚未收到完成/输出文件，不伪造已采样。

监控漏警已锁定：从GPU全0开始raw已无积压，113个CPU忙/GPU0样本被CPU<=5%的错误空闲条件排除，不再归咎日志积压。本轮monitor-r2修正正在独立logs目录准备，暂未替换原monitor。

发现既有PrefixCachePageLedger(maxRecords262144)中ObserveL1每页调用TrimInactiveLocked，上限外不可淘汰时每次遍历全表。实际header纯CPU T0(总6.617s、CMake/SM75标记/make-j36/probe全部rc0)已证明：4096次更新在4097条L1时1.432→309.717ms(216倍)，16385条L1时1.292→1513.619ms(1171倍)，16385 durable时1.196→1759.650ms(1471倍)；live/durable全保留、trim0，GPU/model0。原始logs/debug-evidence-stall-ledger-t0-20261021-r1/RESULT.json与header SHA b999ac6d…39be6f保留，不扩大成生产热PC已实证。

生产临界映射强吻合但属于推算：64层每4层full=16full层×K/V×TP4=128物理pool，页长128，物理页记录数近似合计L1有效tokens。最后可读L1从261248(prefill100352)到263296(prefill102400)，跨262144后104448处pool锁持续busy。当前请求本身cacheMISS，前一请求L3 hit98304，因此不成立‘只有SSD命中才卡’；启用后保存/记账仍会走该路径。

当前只在分支修真实T0缺陷：ObserveL1最多检查64候选、key书签恢复，explicit TrimInactive保持完整结果并改单pass；不抬cap、不删除live/durable/lease/quarantine。原生代理实施、独立代理审查，统一CPU语义/性能gate后才fresh构建。没有改当前服务配置、清缓存、回退或代发请求。当前next Forward内部同步也尚未排除，不能仅凭最后完成块误认CPU所在函数。


## 2026-10-21 缓存账本修复CPU阶段通过，尚未构建/恢复生产

见docs/cache-ledger-stall-repair-20261021.md。actual-header纯CPU已复现旧问题并完成5target联合所有权/发布/性能gate，旧全扫309–1759ms降到6.5–8.0ms，原记录全保留。前三个fixture/编译失败原样保存，未降低guard。新本轮生产build即将启动；当前71839仍挂、没有把CPU通过报成实机修好。


## 2026-10-21 09:07 新库构建成功，实机替换进行中

代码checkpoint3ae254c1683aa3ba066c8f0683243f099224fd10，5target CPU联合gate通过。新build/debug-evidence-stall-ledger-repair-20261021-r1/production已配置/编译exit0，make-j36/显式SM75/error0/[100%] target，通过5ABI/依赖/.debug_line/101Python拷贝。新库SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a。

为最快最小构建，从不可变r1树复制旧对象到新目录，CMake按依赖实际只重编qwen3_5.cpp与model.cpp（实际编译进程峰2，因为仅2个变更consumer，不伪称满36个待编文件），重新链接.so。所有未改CUDA对象复用、旧build哈希不动，没有篡改依赖时间戳。来源见build-artifact/IMMUTABLE-SEED-REUSE.json/ARTIFACT-RESULT.json。

CPU时间对照补充限制：旧probe -O2，新gate Release -O3/-DNDEBUG，47/205/219倍仅同输入观测，不作严格修复因果A/B收益。算法每次最多64访问边界与live/durable/所有权/发布回滚语义通过不受此差异影响。原RESULT不改，COMPARISON-SCOPE.json单独纠正；不为数字再增加重复probe。

按用户既有明确部署授权，现在执行旧71839现场保存与一次正常SIGINT，若退出失败立即报告并停，不擅自循环或清缓存。成功后一次启动新库，保留生产SSD/20261020/全部原参数，中文user+完整debug+15s诊断，新run独立。当前尚未报实机修复验收；真实请求等待用户，不代发。


## 2026-10-21 09:10 最终修复版已部署，等待用户真实复现

本轮最小原生修改为include/utils/prefix_cache_page_ledger.h：ObserveL1由每页全表扫改为最多64候选增量扫描，用canonical key书签，不留失效iterator、不调大软上限、不删活/durable/lease/quarantine记录；显式清理保持完整结果且改单pass。代码提交3ae254c1683aa3ba066c8f0683243f099224fd10。新/旧5target CPU语义及观察对照通过，但old-O2/new-O3不同，时间比仅观测对照、不能称严格A/B收益。三个失败因新fixture/编译适配已精确关闭，原始记录全留，不是多次GPU盲重试。

新库已在独立build/debug-evidence-stall-ledger-repair-20261021-r1/production成功配置/编译（SM75、make-j36、error0），复用不可变旧构建未改对象并实际重编2个header consumer，再链接新库。SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a；依赖、5ABI、.debug_line及101Python/source manifest通过。源和master无合并。

生产实际切换：旧71839在01:08:20.326UTC仅一次SIGINT，01:08:20.954UTC正常退出/端口空，约0.628秒，无TERM/KILL。旧卡死proc/native线程/内存/maps/环境/diagnostics清单保存在新run/OLD-HANG-SCENE.json，旧全部raw和诊断未删。perf样本未收到则仍未收到，不包装成已定位当前PC。新实例01:08:20.958UTC单次启动，API139495/中文user139496/launcher139493；8080 ready。actual mapped.so新inode131743932/SHA、全101Python、manifest提交3ae254c1、CVD0–4/TP0–3/draft4/PSTATE0–4/8080 metrics/诊断sink15s/NUMA与FT_THREADS未设置均核对。

保留生产SSD/20261020、quota256GiB/L2 16GiB/checkpoint interval256及全部原生产参数，没有8192测试覆盖，没有清缓存。新日志根：/mnt/nvme/LLM/0925/logs/user-deploy-stallledger-20261021T010819740837480Z，server.log/raw.log完整原始debug，user.log中文投影，diagnostics为独立fsync快照。r2监控规则11CPUfixture通过，原样复用到新run/monitor-r2，PID140878，每5秒/30分钟，01:09:15.609UTC启动至约01:39:15.609UTC（09:39本地）只退出监控，服务诊断仍继续。

验收边界：本轮新库模型请求代发0，用户现在可开始实际复现。CPU已明确修了账本过阈值扫描悬崖，当前生产复发/性能闭环尚待用户；不宣称所有卡死和GPU利用率问题已根治。当前入口栈/128线程/权限/配额限制原样，实时告警按可信来源区分不确定阶段，不替代故障根因。

原始收据：本phase joint-cpu-r1-verified/RESULT.json及COMPARISON-SCOPE.json，build-artifact/ARTIFACT-RESULT.json，PRODUCTION-READY.json；生产run/READY-RECEIPT.json与ROOT-READY-REVIEW.json，monitor-r2/ACTIVATION-RECEIPT.json。阶段Git仅当前feature分支本地保存，不push/reset/clean/master合并，57项历史删除继续未暂存。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
