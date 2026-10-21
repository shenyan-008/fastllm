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
