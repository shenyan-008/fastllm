> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-20 用户授权已实际部署：** [新版本部署与监控](debug-evidence-deployment-20261020.md)。23:48:55 ready，8080/server284807/colorizer284806，实际新production库d28cc597…94e7d、native5a4b2d04/Pythonb8e46241已核对。中文user与完整debug日志新目录user-deploy-debugrepair-20261020T154610621587450Z-284801；独立5秒/2小时监控。只启动一次，未停止旧服务（启动前已无服务），未发推理请求，断连实机验收待用户；master未改。下方历史“未部署”状态已过时。

# 请求观测事实与断连生命周期修复（2026-10-20）

记录时间：2026-10-20T15:13:11.267459+00:00。分支feat/inference-per-second-status-20261020，master保持5aeae878，当前服务167197不动。用户已授权修复/新目录构建；用户实际请求和运行切换仍由用户发起。

## 实证触发

- 8dd57a67与30d6bbf5均在断连abort后出现phase unknown/三层capacity unavailable，旧reporter继续运行。
- 30d6bbf5在22:53:09.649断连，约58.885秒；到23:06:59还打印心跳。客户端/代理超时仅为怀疑，发起断连的一方未知。
- 前一全MISS已由保存token证明：系统模型说明被替换、净增加238tokens；不是图片变更。不能放松缓存身份检查以假装修好。

## 候选代码范围

1. 原生handle复用代次、早期状态绑定、阶段转换/采样时间、清理完成与观察者注销分开。
2. Python断连/取消/异常/正常结束保证reporter终态和stop，按request id安全注销，关闭观察不再伪造缓存层故障；原始错误保留。
3. L1同时try-lock全部必要池，独立各层采样范围；SSD stat失败不伪造0。原始写入队列/内存信用与RSS峰值、匿名/文件页、swap数据留debug，user不新增资源噪声。
4. SSD读取/导入/总恢复耗时分口径，user复制匹配分母的总耗时；source capture timestamp优先。
5. 原始token前缀/媒体身份、SSD候选拒绝与配套快照拒绝原因有界留痕，不保存全prompt，不改缓存匹配规则。

## 本阶段状态与验收

候选完整后只做一次联合CPU/T0/API生命周期/旧raw回放 gate；已有source AST/diff检查通过，正式联合尚未执行。包含Disconnect/GeneratorExit/ValueError/一般异常/并发finish/handle复用/短请求先完成后绑定/SSD stat失败/真实finder拒绝分支。CPU/T0可以提前复现，不需要GPU模型请求或长跑。

证据目录 logs/debug-evidence-repair-20261020-r1；新构建根 build/debug-evidence-repair-20261020-r1，生产CMake只进其production子目录，-j36/SM75。联合通过才构建，失败保留并只修具体失败项。无部署、无实测授权继承。

## 联合CPU阶段结果（2026-10-20T15:18:03.626025+00:00）

首轮119项，2failure/1error/2skip；实际原生status/capacity/finder和新增断连API用例通过。已修provider有效数据未标observed的兼容错误；两处旧时间测试改为固定查询时钟/复制source时间。受影响22项定向复核全部通过，无skip，包含此前缺probe导致skip的原生raw用例。剩余1项需新native库的上下文测试待构建后定向验证。实际raw三模式/语言回放全部无损，user无资源内部字段。原始失败和修正结果分别保留，不重新跑无关通过项。新生产构建下一步，无部署/模型请求。

## 并行复核与原生构建

记录时间：2026-10-20T15:33:34.017519+00:00。
- 用户明确允许子代理并行后，独立构建/生命周期审查/部署材料三路执行。
- 原生5a4b2d04全新production构建rc0、error0、编译进程峰值68、仅SM75，依赖与4项ABI通过。库SHA d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d。
- 独立评审CPU复现两条句柄复用边界：容量错误-3原生已释放后API误abort；正常-1后HF尾片yield遇取消也可能误abort。仅Python最小修复：-2/-3统一安全release；原生负终态返回后立即callback释放API所有权，并跳过释放后的裸handle统计采样。
- 四API容量错误回归与尾片真实生产方法AST回归完成，最后受影响29项全部通过0skip。首轮SSE断言未先JSON解码导致两subtest失败，修正夹具后通过，失败原始保留。
- 原生源码未动，不重复编译；最终Python文件须单独同步到新production包，manifest必须记录native_commit与python_commit，不用单一HEAD掩盖来源。
- 部署脚本已syntax通过且未执行；当前用户侧服务PID260000（用户自行切换），助手没有启停。

## 最终交付收据：构建完成，等待用户切换实测

记录时间：2026-10-20T15:38:14.747142+00:00。
- 新构建：build/debug-evidence-repair-20261020-r1/production。
- 原生提交5a4b2d04；最终Python提交b8e46241；100个Python文件逐项SHA一致，manifest明确区分来源。
- 库SHA256：d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d。
- cmake/make rc0，-j36，编译进程峰值68，error0，仅SM75；ldd无缺失、4项ABI齐全。
- 119项联合首轮的3个问题经定向22项修正复核关闭；原生raw原skip补跑通过。独立review复现容量-3与正常-1尾片取消两种handle复用误abort，最小Python修正后受影响29项全通过；最后新包原生库依赖的2项mocknative上下文检查全通过0skip，原先待新库检查已闭合。保留所有首轮失败；不把这些当成GPU推理验收。
- 真实raw en/zh/debug回放全部无损；user资源诊断隐藏，debug保留采样/所有权和候选拒绝事实。
- 中文：bash /mnt/nvme/LLM/0925/logs/debug-evidence-repair-20261020-r1/deployment/DEPLOY-ZH.sh
- 英文：bash /mnt/nvme/LLM/0925/logs/debug-evidence-repair-20261020-r1/deployment/DEPLOY-EN.sh
- 两个脚本syntax通过，READY-RECEIPT为ready_for_user_start_not_executed。用户自行停止旧前台服务后运行；8080占用将拒绝启动，脚本不杀旧进程。新日志使用独立user-deploy-debugrepair目录，避免混多PID。
- 终端/user.log为en/zh user投影；server.log/raw.log完整debug，启动阶段原样，prefix_cache_log_level显式debug，DIRECT_IO仍0。
- 助手没有部署/启停/发模型请求/写生产SSD；最后只读8080为PID260000，6个保护文件SHA/inode全匹配。master5aeae878未改，57项历史删除未暂存。
- 源码提交：ca4e4629（主候选）、5a4b2d04（首轮修正）、b8e46241（独立review终态句柄修正）；文档提交另记。

### 交付边界

已修复代码并完成CPU/构建/产物范围：断连终态与心跳停止；缺观察源不再伪造缓存失败；已释放native handle不误abort复用请求；阶段/容量采样时钟、SSD时间范围、bounded原始诊断来源。
尚未验收：真实GPU请求和性能。客户端/代理为何断连（30d6bbf5约58.885秒）未归责；用户插件注入导致前部系统文本替换有实际token证据，但插件源码未查；内存增长不等于泄漏，未证明OOM。上述事项不能因本次构建通过而关闭。

最终权威收据：logs/debug-evidence-repair-20261020-r1/FINAL-RECEIPT.json、build-artifact/ARTIFACT-RESULT.json、deployment/READY-RECEIPT.json。旧历史表述保留，不以其PID/验收状态覆盖本节。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
