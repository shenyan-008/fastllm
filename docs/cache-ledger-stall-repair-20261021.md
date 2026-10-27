> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

# 缓存账本超限CPU空转：修复与验收（2026-10-21）

现场生产API71839、native9bb/Python61b，135876-token请求在104448停住，75651单CPU100%、GPU全0；API取消后native不结束、后请求排队。三份15/30/45秒独立快照真实留存，原生入口栈不等于当前热PC。当前热PC尚待用户perf采样，不能把推断包装成已实证。

## 已实证缺陷与修复

PrefixCachePageLedger默认maxRecords262144是inactive软清理目标。旧ObserveL1每次更新均TrimInactiveLocked，上限外全live/durable不可清理时每次全表扫描，形成每物理页重复遍历全账本。实际header CPU T0已复现216–1471倍上限悬崖；当前L1 used261248→263296跨该阈值后持续busy，与现场高度吻合（由128物理pool/页128推算，未实读ledgerSize）。

新ObserveL1每次最多检查64候选，用一个canonical key跨调用恢复，不保留失效iterator/裸指针、不引入无界队列；原淘汰条件/原上限保持，活记录、durable、pending、lease/ref、quarantine全部保护。显式清理/批量发布/登记仍做完整清理，改单pass，避免每删一条重扫前缀。

## 联合CPU验收

五target全部exit0：core旧9控+新有界/恢复/rehash/COW、adoption view、当前生产publication text/media/rollback、128身份commit、原输入threshold探针。相同4096次Observe：4097 L1 309.717→6.546ms(47.32倍)，16385 L1 1513.619→7.392ms(204.78倍)，16385 durable1759.650→8.020ms(219.41倍)，全部原live/durable记录保留。新路径不是GPU吞吐测速，当前卡住服务尚未恢复。证据logs/debug-evidence-stall-ledger-repair-20261021-r1/joint-cpu-r1-verified/RESULT.json。

验收前三个失败全部保留：旧ViewLedger adapter未继承带cap构造、原json11按值range-loop警告被新gate的-Werror升级（只该未改vendor TU保留warning非fatal、其余仍Werror）、新增COW fixture无lease非法换物理页被正确guard拒绝。仅修fixtures/编译适配，未放宽所有权/断言；随后只续编受影响目标，失败core定向复核，其他四项首次运行，旧baseline不重跑。

## 构建与生产边界

下一步新build/debug-evidence-stall-ledger-repair-20261021-r1/production，显式SM75/-j36，沿用诊断符号与原选项。从本轮已验证r1原生构建只读复制对象到新目录，CMake重新配置并按依赖重编修改头文件的消费者，未改CUDA对象可复用；不修改旧build、不伪造mtime或声称全量clean编译。新库SHA/ABI/101Python/符号核验后才考虑部署。当前挂起实例保留，不据构建成功宣称实机恢复，未代发新请求。

监控漏警CPU<=5%条件已修，monitor-r2 11项CPU fixture通过、126018实际后台运行；当前样本CPUhot/GPU0已写alerts，原monitor/全部失败日志保留。最后structured事件已旧故明确标注source_unreliable/last-confirmed，不能装作当前阶段精确定位。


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


## 2026-10-21 09:20 master对照与监控保证边界（只读复核）

用户质疑本轮GPU不稳定与master差异。已实际git show master5aeae878确认：默认ledger cap262144、ObserveL1末尾full trim、无候选时每次全表扫描以及Qwen onRecordPage调用路径在master也存在。因此已T0证明的算法缺陷不是9bb首次引入；但当前真实热点未取得、相同请求/缓存/环境/编译设置性能A/B未做，不能据此排除本轮退化或责怪用户。

当前分支相对master新增debug热路径：原生diagnostic registry mutex/每operation开始结束对象/时钟/TID、首次入口backtrace/dladdr、读端短持锁拷贝，以及每秒容量采样。它们有实际开销；短图片功能实测不代表长上下文/并发/性能无损验收。master未观察到该现象的原因当前未证实。当前产品源码未进一步修改，不启停、不新发模型请求。

当前monitor140878已live核对至09:19:55仍success，每5秒，约09:39到期，仅落盘无external notifications。CPU热/GPU零旧漏警规则已修并11fixture过，日志来源旧/积压则分类source_unreliable；不保证对话自动通知、不把记录能力说成所有故障根因必可还原。独立watchdog15s无真实进度写诊断，仍有thread/byte/权限和预算边界。

新139495的两个用户请求均已有normal native_closed/API ok；最后请求09:17:13完成、复用135168tokens、nativeavg86.436tokens/s，当前0GPU为请求结束后idle。两条新请求不能替代长期或同条件A/B验收，更不能证明之前全卡0/卡死已完全消除。原始raw与monitor样本可核对。只读对照报告MASTER-COMPARISON.json由native审查代理提供，旧所有证据不改。


补充时间范围：上节“idle”仅指09:19:55监控样本；后续只读09:20:29 raw已见第三用户请求858794bc…75b7400d在decode，L1复用139264、未缓存2658、原生窗口86.973tokens/s，尚未据此宣称长期性能通过。任何当前状态必须带实际样本时间，不能将已过时idle描述当持续现场。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
