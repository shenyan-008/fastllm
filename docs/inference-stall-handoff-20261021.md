> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 最新构建规则：从下一次新启动构建起，全部构建统一默认 30 线程（`make -j30` / `cmake --build ... --parallel 30`），已启动的构建按原配置继续，不因本次规则变更中断；后续新构建覆盖旧 36 线程及“必须吃满 CPU”要求，避免影响其他项目和服务。显式 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）和固定目录规范保持。本文旧阶段中的 `-j36` 及历史计划仅保留当时记录，不再作为后续执行依据；历史收据不改写。**

## 2026-10-21 14:27（+08）最新状态：master已实测，feature计时包未部署

这是唯一完整交接入口；以下本节覆盖后文09:41及之前的历史状态。详细新进度和完整待审命令见 [4K预填充定位](prefill-gap-diagnosis-20261021.md)。

- 继续开发分支 `feat/inference-per-second-status-20261020`；新代码69e2576f只增加debug块内计时，CPU/T0、SM75构建和静态核验通过。新包 `build/feature-prefill-gap-20261021T053046573166Z/production`，最终库SHA `a5a3aa7722ae9fd83766c74fb7264567816a8b2246f013b3dfcf0859c7ac32f6`，14:15:04（+08）验完，尚未部署/实测，性能未修好。
- 用户批准的master新包已部署，14:27只读核对API51097/显示51098/launcher51095，8080归51097，maps/PYTHONPATH实际指 `build/master-rebuild-20261021T041505274202Z/production`，库SHA `06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba`。旧139495/71839均为历史run，不能混用。
- 当前master日志 `logs/user-deploy-debugrepair-20261021T044933903270Z/`。已完成一次4K单并发图文请求，native prefill1354.440tokens/s；GPU0–3实际记录到0–100%变化。功能完成不等性能通过，历史1600+未做严格同条件A/B。
- 证据 `logs/master-single-c1-4k-20261021T045442285711Z/`；监控已于13:00:37.835（+08）正常结束，当前无持续GPU监控，未自动续开。
- 源码发现target→draft→同边界checkpoint串行路径，仍缺各段runtime耗时；不能据源码结构或NVML低点断言唯一根因。不得承诺所有阶段/五卡每个样本100%，也不得改变既有吞吐计量来达标。
- 替换feature服务必须先展示完整命令并获用户确认；当前尚无本候选批准，不停master、不发新模型请求。下一次若获准仍只单并发4K，不升上下文、不清/改SSD20261020，旧4K输入可能命中缓存必须如实记录。
- 后续新启动构建默认30 jobs，已跑的36继续完成、未中断，SM75保持。master仍5aeae878，57项历史删除不暂存、不恢复；不push/合并/reset/clean。原始空转、native取消未退出及长期泄漏等均未闭环。

以下为09:41及之前完整历史证据；旧“当前、尚未部署、后台监控”必须按所属时间理解。

> **2026-10-21 master 全新构建完成，尚未部署。** SM75/-j36及静态产物核验通过；按用户最新指令，先展示完整命令，确认后才能部署。保留debug、中文user、SSD/20261020。空转与性能回退仍未闭环。详见 [构建与待审命令](master-rebuild-deploy-review-20261021.md)。

> **最终时点：09:41:50(+08)，后台监控已于09:39:15到期退出；API仍活着。本轮没有续开，空转仍未闭环。** 详见本文末节与FINAL-TIME-CHECK.json。

# FastLLM 请求空转/卡死：当前完整交接（2026-10-21）

本文件是唯一当前入口，旧“已完成/已部署/待首次复现”仅为历史。用户最新仍报告“请求一直在空转”，要求换 AI 接手。最终空转、GPU 在请求中 100%↔0%、取消后 native 未退出、当前分支相对 master 的性能回退，均未完整闭环；不能说已经彻底修好。

本轮交接只读核对和更新文档，不再改代码、构建、部署、重启、回退、清缓存或发模型请求。新 AI 先只读重核，再由用户指定具体动作，不据旧一次部署或两请求实测授权自动再次启停。

## 1. 当前源码与运行现场

- 根 /mnt/nvme/LLM/0925；唯一源码 /mnt/nvme/LLM/0925/fastllm。
- 分支 feat/inference-per-second-status-20261020；最后部署代码 3ae254c1683aa3ba066c8f0683243f099224fd10；文档 HEAD 随交接提交变化，接手看 git log -1。
- protected master 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d，未合并/未改/未 push。
- 工作区仅57项 evidence/ple-ssd-20261001/ 历史删除未暂存；禁止恢复、删除、暂存、reset/clean。
- 当前 build /mnt/nvme/LLM/0925/build/debug-evidence-stall-ledger-repair-20261021-r1/production。
- 实际 libfastllm_tools.so SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a，09:27快照 inode131743932 与 maps 一致。
- API/user/launcher 139495/139496/139493，8080，物理0–3 TP目标、4为DFlash草稿。
- 当前日志 /mnt/nvme/LLM/0925/logs/user-deploy-stallledger-20261021T010819740837480Z，含server.log/raw.log/user.log/diagnostics/monitor-r2。
- 缓存 /mnt/nvme/LLM/0925/SSD/20261020 保留；quota256GiB、L2 16GiB、checkpoint interval256。
- 模型 /mnt/nvme/Qwen/Qwen3.8-27B-FP8；draft /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2。
- 生产 CVD0,1,2,3,4，TP逻辑0–3/draft4，FP8 KV，gpu_mem_ratio0.96，max_batch8，low_gpu_mem；没有8192测试上下文覆盖。NUMA/FT_THREADS unset。
- OBSERVABILITY_MODE=debug；中文仅 --mode user --user-language zh 固定标签，raw/debug/启动/原始错误不翻译。DIAGNOSTIC_LOG_DIR=当前run/diagnostics，阈值15秒；DIRECT_IO=0保持日常页缓存。
- 完整真实参数/环境在当前run/READY-RECEIPT.json，不凭记忆重造。

## 2. 最新只读快照与用户报告分歧

证据 logs/debug-evidence-stall-ledger-repair-20261021-r1/handoff-current/SERVICE-SNAPSHOT.json，时间 2026-10-21 01:27:28.011045 UTC / 09:27:28.011045 +08，不是接手时的现在。

该时点139495/139496/140878存活，8080属于139495，实际新库maps/SHA匹配。当前run六个真实用户请求均各有一次API status=ok及native_closed；未见快照范围内active/queued/nativepending。最新请求 fastllm-Qwen3.8-27B-FP8-c90e0289c4184016b954855c6167a675，最后token01:25:07.875Z，API完成01:25:08.481Z。

monitor sample219（01:27:25.714980Z）年龄2.296秒、success=true/backlog0/无relevant请求；CPU约1.79%单核口径、GPU0–4全0。最近告警为monitor_source_unreliable/event_clock_stale_or_missing：请求结束后只有无时钟水位行，不代表该时刻请求卡死。RSS22,514,856KiB、HWM22,828,880KiB、VmSwap0、共享cgroup OOM/oom_kill0；不能据此排除长期泄漏。

当前run/diagnostics文件0，当前run及ledger修复phase范围无perf文件；不能扩大成全项目任何位置都无perf。

用户仍报告空转，保留为未闭环。服务端终态不证明客户端收到完整SSE/工具结果。下一AI先对齐实际卡住的public request ID/时间/客户端收到的流：不能拿六条ok否认用户，也不能把旧71839卡死当作当前139495已卡死。优先读已有日志；确实缺ID再简短询问，不要求先重发长请求。

## 3. 历史真实空转（71839，不能与当前混用）

旧run /mnt/nvme/LLM/0925/logs/user-deploy-stalldiag-20261021T001624289280363Z。
旧build/debug-evidence-stall-20261021-r2，native9bb1d7dc/Python61b70c2d，库SHA4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0。

- 4ff4107976024cda949c9b5003f2c8a8 输入135368，SSD命中98304、新计算37064；prefill74.0908s/500.251tokens/s，18完整2048块计时37.8958s、块间空档33.2568s；74个prefill资源样本中20条目标GPU0–3全0。
- 21530545074340eabbf246498e3b1216 本次cache MISS，00:26:52.819Z（08:26:52.819本地）最后推进104448/135876，native线程75651单CPU约100%、GPU0–4全0。
- 00:29:59.835Z API cancelled，但native长期没返回，后续请求排队。APIcancelled不等native_closed。后来SSDqueued/working/credits/inflight全0、admitted=terminal82，CPU仍忙，不能一概说等后台写盘。
- 独立诊断00:27:07/22/38Z实际三份在旧run/diagnostics/request-1fb3d2503979bd62-*.json，含native_forward线程75651、worker/API等待；入口栈不是当前热PC。
- 旧现场无OOM证据，RSS约24.9GiB、可用约33.7GiB、进程Swap0；泄漏未长期验收。
- 旧进程在用户部署授权下01:08:20.326127Z一次SIGINT，01:08:20.954449Z退出/端口空，0.628322s，无TERM/KILL。旧TID75651已失效，不能再用旧perf命令采当前线程。
- 旧现场清单保存在新run/OLD-HANG-SCENE.json。旧run/analysis-gpu-util/保留CURRENT-STALL-AND-MONITOR-AUDIT.json、REQUEST-PHASE-SUMMARY.json、ACTIVE-LONG-ZERO-SAMPLES.json、ACTIVE-LONG-CHUNKS.json、LIVE-HANG-SOURCE-REVIEW.json等。
- perf普通权限被perf_event_paranoid4禁止，sudo需要用户密码；gdb/eu-stack未提供。用户选择会执行2秒perf，但未收到完成或文件，不能伪造拿到当前PC，不得改系统权限绕过。

## 4. 已复现修复的ledger缺陷与未闭环范围

旧PrefixCachePageLedger默认maxRecords262144是inactive软清理目标。ObserveL1每物理页末尾TrimInactiveLocked，上限外全live/durable不可淘汰时每次全表扫描，形成CPU工作放大。实际header CPU探针已秒级复现216–1471倍上限悬崖，live/durable均保留、trim0，无模型/GPU。

旧T0 logs/debug-evidence-stall-ledger-t0-20261021-r1/RESULT.json，旧header SHA b999ac6daa0645429aee79adb27f1e9377f0e6a3b43b6f386dfc0fac7639be6f。生产L1used261248→263296跨262144后104448处池锁busy，与该路径高度吻合；64层每4层full、K/V×TP4共128池、页128推导记录规模，但未实读ledgerSize、未拿旧热PC，不能说唯一根因实机已锁定。

3ae254c1最小修改include/utils/prefix_cache_page_ledger.h:246/983：
ObserveL1每次最多64候选、单canonical-key书签；不跨调用持unordered_map iterator/裸指针，无无界队列；不抬cap、不改淘汰资格，不删live/durable/WRITE_PENDING/lease/ref/quarantine。显式TrimInactive、batch/register完整清理仍保留，改单pass并reset书签。

5target CPU联合通过：ledger_core原9控+新有界/恢复/rehash/COW、view_ledger、当前生产publication text/media/rollback、128identity commit、同输入threshold。证据logs/debug-evidence-stall-ledger-repair-20261021-r1/joint-cpu-r1-verified/RESULT.json。

观测309.717→6.546、1513.619→7.392、1759.650→8.020ms均保全记录，但旧-O2/新-O3/-DNDEBUG不同，47/205/219倍不是严格修复A/B收益；COMPARISON-SCOPE.json单独纠正，原RESULT不改。不为数字重跑baseline。

三次失败均留：
1 joint-cpu-r1：旧ViewLedger adapter没继承带cap构造；测试补继承。
2 joint-cpu-r1-corrected：未改json11按值range-loop warning被新gate Werror升级；只该既有vendor TU保留warning非fatal，本次代码仍Werror。
3 joint-cpu-r1-final：新COW测试无lease非法改physical page0→4096，被正确guard拒绝；只改fixture同page0、generation1→2，guard未放宽。
最终只续编受影响目标/core定向复核，其余四项首次执行，无重复GPU。禁止把失败删掉或包装为一开始全通过。

## 5. 构建部署与Git口径

当前build见第1节，显式SM75、make-j36、CUDA13.4、原NUMAS/SQLite选项、诊断符号ON。新目录只读复制已验旧r1对象，CMake重新配置、按依赖实际重编qwen3_5.cpp/model.cpp后链接；未改CUDA对象复用，实际编译进程峰2，不能说全量clean或数十并发待编。
本phase/build-artifact/ARTIFACT-RESULT.json、IMMUTABLE-SEED-REUSE.json、make.log等原样保留。error0、100%target、sm75-only、依赖、5ABI、.debug_line、101Python一致。

主要代码提交9bb1d7dc（独立诊断）、61b70c2d（user终态不复活）、3ae254c1（ledger）；3ee5bc38/04277297及本轮最终为文档提交，实际库不随文档HEAD改变。最新文档提交看git log -1。

当前run/READY-RECEIPT.json、ROOT-READY-REVIEW.json与phase/PRODUCTION-READY.json核验真实maps/inode/SHA/101Python/环境。生产参数/SSD/20261020原样，没有8192测试覆盖；模型请求由用户发起。本轮交接0请求/构建/启停。

## 6. master与性能责任

git show确认master5aeae878也有同一ledger fullscan与Qwen callback路径，非9bb首次引入。但本轮没有同输入、同缓存历史、同环境、同编译设置master GPU A/B；不能解释用户以前master没出现，更不能据旧bug存在排除本轮回退。
新增debug registry全局mutex、operation分配/时钟/TID、首次backtrace/dladdr、短持锁拷贝、每秒容量采样确有成本。短图片T1、CPU通过不等长上下文/并发性能无损。当前仍不能自证无责。
证据phase/MASTER-COMPARISON.json、MASTER-RESPONSIBILITY-REVIEW.json、handoff-current/REVIEW-NATIVE.md/REVIEW-LIFECYCLE.md。

## 7. 诊断与监控真实能力

独立watchdog仅debug活跃请求，15秒无真进度触发；normal provider/reporter/logger卡住时独立ABI不拿model/status/cache锁并直接fsync sidecar。文件request_diagnostics.py、include/utils/request_diagnostics.h、pytools.cpp的get_request_diagnostics_llm_model。
包含native operation/resource/tid/time/generation，Python当前帧（不读locals）、/proc wchan/syscall/stack/status、内存/maps及明确错误；优先实际running TID。

原生栈为首次同代次operation/resource/tid入口8帧、最多16标签，可能先耗尽，标记first_operation_entry_same_label_not_current；不是当前native用户态栈。最多128tasks，旧实测190–195；kernel stack errno13真实保留。每episode3份，真进度后恢复；单请求16份/16MiB、进程10分钟16份/16MiB、目录128MiB不删历史。不能保证永不漏诊或所有故障无需复现。OS时间真实采集但外部UTC同步未核验。

旧monitor CPU<=5%条件漏掉CPUhot/GPU0的113条样本，故障时raw已追EOF，不应归咎积压。monitor-r2 11CPUfixture已修，CPU高不抑制，保留APIterminal/nativepending与排队，拒收Auto坏身份。
但来源陈旧/积压时降级monitor_source_unreliable，不能宣称已精准按请求识别卡死；idle时也会有该噪声。它只落盘、无external notifications/自动进程控制，不会自动给本对话发消息，不等AI持续盯盘。
140878约2026-10-21 09:39:15(+08)只退出monitor，服务继续；新AI接手可能已到期，必须核对，不自动续开。请求内watchdog不依赖30分钟monitor，但有上述预算/权限边界。
monitor-r2代码只在logs不在源码Git，必须保留脚本、CPU-FIXTURE-RESULT.json和采样/alerts。

## 8. 已消耗验收与其他边界

logs/debug-evidence-stall-20261021-r1：
- joint-r1/RESULT.json：140项0fail0error1源码无库skip；packaged定向2原方法0skip关闭，不能拼为长期GPU验收。
- runtime/RUNTIME-RESULT.json：唯一一次GPU5–9/18081两请求，额度已用，原passed=false/exit1不改。图3 normal1720in/16out约5.295s；图4 role后1.001s断连。
- 原gate把API取消后约1.034秒真实native有限收尾progress判为ghost；debug需保留，user实际会重显3条prefill/首token，61b已修。不能抹去原失败或说所有native晚事件是假心跳。
- runtime/diagnostics三份来自正常请求，不是死锁被实际修复；native/RUNTIME-SEMANTIC-REVIEW.json仅入口地址符号化。
- user-closure-r1首次61项3fail1可选probe skip保留，修parser尾空白与夹具后user-closure-r2只复核4项0fail0error0skip；实际同raw中英晚显示3→0、raw/server字节保持。
- python/artifact-result-r1/RESULT.json为ABI/原skip2方法/真实raw回放；r2-validation/RESULT.json与logs/packaging-r2/PACKAGE-RESULT.json是原生9bb/Python61b的独立包，不是另一次GPU实测。

输入均来自测试/prompt.txt（严格GB18030前8物理行，UTF8失败保留）、测试/3.png/4.png；原始大小/mtime/SHA/tokenizer出处在runtime/INPUT-MANIFEST.json/INPUT-SOURCE-MANIFEST.json，正式两输入均1720tokens。不临时换目录，已有CPU证据复用，不重跑147K/256K长定位。

旧8dd57a67全MISS另有token证据：前762相同，系统模型名被v1.eyJ…路由串取代净增238；相同图摘要、后文按238偏移一致，检查点从2048起。用户怀疑自有插件提示词注入；不归责官方Harness，不把它与当前CPU卡住合为一个原因。
B21 SSD-to-L1 20K、117K/256K最终性能未验收。逐物理页debug196607行/diag1252.934ms为实在开销，但不能单独解释全部33秒空档；旧新debug与checkpoint256同值，不能称本轮新开启造成。
旧SSD/20261019约65GB用户同意舍弃但未删；v4_record_length服务/离线差异用户已关闭，不再重开/重建/内容读。
L1/L2/SSD容量已有真实采样口径，busy与观察注销不是缓存被清空；不是100%同步同一时刻各层值。

## 9. 新窗口先做什么

完整读本入口、AGENTS/LIMITS/AGENT_HANDOFF/TASK_STATUS、EXPERIENCE最新记录、SERVICE-SNAPSHOT.json及按需证据。每行动先实时actions+fsync，日志失败停动作。建议现phase/audit.py '<JSON argv数组>' '<目的>'；不要把JSON.stringify当shell转义。
先只读重核branch/HEAD/master/57历史删除、实际maps/SHA/8080/PID、monitor到期/最新真实请求/诊断；差异先报告。先区分用户当前客户端等待与服务端native/API事件，缺真实ID再简短问，不逼用户反复长跑。
后续实现最小且可不冲突的改动一次完成/一次联合验收；明确失败只修受影响/未执行项，禁止猜测重试与无关扩展。阶段汇报、中文本地Git/EXPERIENCE/交接即时更新。构建只新build目录、-j30显式SM75；日志只logs；真输入只测试；启用磁盘缓存只SSD。能后台后台，先T0/T1提前复现。
GPU0–4当前生产，5–9仅历史两请求T1；真实新推理/启停等由用户当轮指定。禁止push/reset/clean/master合并。网络必要时用户允许代理192.168.3.247:42049，当前文档无需联网。部署命令如被要求给完整字面命令，不只丢脚本路径。

## 补充：不要复用已经被否定的定位推断

仅“last_completed=104448 + native_forward仍活跃 + 当前无Capture scope”不能断言CPU必在上一块后的缓存区，也可能已进入下一Forward内部；必须有真实当前PC或精确分项证据。普通graph barrier在多模态2048 prefill路径的门控不满足，不能拿发现某个yield循环就宣称卡在该循环；旧线程已退出，旧入口地址用git show 9bb对应行，不能拿新ledger改动后的同行号错误解释。

user终态过滤仅保留最近4096个public owner，FIFO有界，错误仍显示，新public ID复用handle允许；不得宣称永久记住所有历史请求。新增诊断没有改已存在GPU同步调用数，也不能由此推断性能等价。当前客户端空转若对应服务端已closed请求，需核对真实同ID的SSE终态/HTTP断连/客户端工具链，不能重新归责“缓存前缀变了”而忽略实际用户等待。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
