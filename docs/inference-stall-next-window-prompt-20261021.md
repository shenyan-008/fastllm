> **2026-10-21 最新构建规则：从下一次新启动构建起，全部构建统一默认 30 线程（`make -j30` / `cmake --build ... --parallel 30`），已启动的构建按原配置继续，不因本次规则变更中断；后续新构建覆盖旧 36 线程及“必须吃满 CPU”要求，避免影响其他项目和服务。显式 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）和固定目录规范保持。本文旧阶段中的 `-j36` 及历史计划仅保留当时记录，不再作为后续执行依据；历史收据不改写。**

# 新窗口完整接续提示词（2026-10-21）

你接手 /mnt/nvme/LLM/0925 的 FastLLM 空转/卡死排查。先完整读取：
/mnt/nvme/LLM/0925/fastllm/docs/inference-stall-handoff-20261021.md（唯一当前完整交接）
以及 fastllm/AGENTS.md、LIMITS.md、AGENT_HANDOFF.md、TASK_STATUS.md，
/mnt/nvme/LLM/0925/EXPERIENCE.md 末尾2026-10-21记录，
/mnt/nvme/LLM/0925/logs/debug-evidence-stall-ledger-repair-20261021-r1/handoff-current/SERVICE-SNAPSHOT.json。

最重要：用户最新仍说“请求一直在空转”。原始空转、GPU100%↔0%、取消后native未退出、当前分支性能回退没有完整闭环，禁止说已彻底修好。已做的是独立诊断/user终态过滤和一个已CPU复现的ledger超限全表扫描修复；CPU通过/构建/ready不等原故障根治。

先只读重核和汇报，不自动改代码、构建、部署、重启、回退、清缓存或发模型请求；后续动作由用户指定，不据旧一次部署/两请求授权自动继续。每个动作先写logs/actions.jsonl并fsync，推荐：
python3 /mnt/nvme/LLM/0925/logs/debug-evidence-stall-ledger-repair-20261021-r1/audit.py '<JSON argv数组>' '<目的>'

源码 /mnt/nvme/LLM/0925/fastllm；分支feat/inference-per-second-status-20261020。
最后部署代码3ae254c1683aa3ba066c8f0683243f099224fd10，文档HEAD以git log -1为准。
master必须仍5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d，未改/未合并；
57项evidence/ple-ssd-20261001/历史删除未暂存，不能恢复/删除/暂存。

当前build /mnt/nvme/LLM/0925/build/debug-evidence-stall-ledger-repair-20261021-r1/production，
库SHA d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a。
最近API139495/中文user139496/launcher139493，8080/GPU0–4；
原缓存SSD/20261020保留，生产参数未加8192测试限制。
当前日志 /mnt/nvme/LLM/0925/logs/user-deploy-stallledger-20261021T010819740837480Z/：
server.log/raw.log/user.log/diagnostics/monitor-r2。
monitor140878每5s、仅30分钟，约2026-10-21 09:39:15(+08)到期，只落盘、无对话主动通知；接手可能已结束，要重核，不自动续开。请求watchdog15s无真进度抓证据，入口native栈不是当前卡住函数，有128线程/权限/预算边界。

最新快照09:27:28(+08)：该run六请求均API ok/native_closed，最后01:25:08.481Z终态，当时未见active/queued。用户仍报告空转，这是未解释分歧，先对齐真实public ID/时间/客户端流，不能用六条ok否认用户，也不能把历史71839混成当前139495。
历史旧71839：cache MISS请求21530545…8e3b1216停104448/135876，75651单CPU100%、GPU全0，API取消后native未返/后请求排队，旧run/diagnostics有3份现场。旧进程已单次SIGINT退出，旧TID不能再采；perf结果未收到，不能假称已拿当前PC。

ledger旧cap262144超限时每ObserveL1重复全表扫，actual-header CPU已复现。3ae改最多64访问/key书签、原cap/资格/所有权保护不变，5target CPU已过，新库已部署。三个fixture/编译失败原样留在joint-cpu-r1*；旧-O2/新-O3的47–219倍仅观测，不是严格A/B收益。
master源码也有旧缺陷，但本轮没有同条件master GPU A/B；新增诊断全局锁/分配/回溯/容量采样性能回退未排除，不能自证无责。
关键证据在logs/debug-evidence-stall-ledger-repair-20261021-r1：
joint-cpu-r1-verified/RESULT.json与COMPARISON-SCOPE.json，
build-artifact/ARTIFACT-RESULT.json、PRODUCTION-READY.json、MASTER-COMPARISON.json及handoff-current两份REVIEW。
早前logs/debug-evidence-stall-20261021-r1/runtime/RUNTIME-RESULT.json原gate=false，两请求额度已用，不能改成passed或重复GPU。

第一步只读重核branch/HEAD/master/57删除、实际maps/SHA/PID/8080、monitor时效、最新真实请求，再汇报差异和未确定点，让用户指定后续。
后续必须最小、可不冲突的完整实现与验收一次合并；阶段汇报/中文本地Git/EXPERIENCE和交接即时更新。失败保留，禁止盲重试/无进度路线/无关扩展。
构建只新build目录、-j30/显式SM75；日志只logs、实机输入只测试、磁盘缓存只SSD；先CPU提前复现，禁止147K/256K长跑定位。master不合并、不push/reset/clean。旧SSD20261019的v4差异已由用户关闭，不重开或清理。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。

最终时点补充：09:41:50(+08)已确认monitor140878于09:39:15.684070到期退出，API139495仍活着，本轮未续开监控。不能沿用前文“可能到期”的旧时态，接手先重核。独立请求诊断配置与完整日志仍保留，不等于后台资源监控仍在。
