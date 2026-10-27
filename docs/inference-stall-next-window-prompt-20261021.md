> **追问补充与更正已单独核验：[证据问答与45提交审计](snapshot-copy-repair-evidence-qa-20261021.md)，必须先读。** master用户后续有>=100K/复用/长输出（最大131521），并非只有助手4K；306.425ms是两个边界整个TryRecordPagedCache之和，不是纯linear D2H。两次旧包切换操作者/授权/退出信号未知，5613没有本AI线程现场；不复用GPU/T1授权。

你接手 /mnt/nvme/LLM/0925 的 FastLLM GPU波动/请求长停顿排查。用户要求换AI接手；本窗口第一步仅只读核对汇报，不自动修改、构建、部署、启停、清缓存或发模型请求。

先完整读取：
1. /mnt/nvme/LLM/0925/fastllm/docs/snapshot-copy-repair-handoff-20261021.md（最新完整交接，必须全文）
2. fastllm/docs/inference-stall-handoff-20261021.md（原始完整故障证据）
3. fastllm/AGENTS.md、LIMITS.md、AGENT_HANDOFF.md、TASK_STATUS.md，以及根EXPERIENCE.md和fastllm/EXPERIENCE.md末尾记录。
4. /mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/handoff-current/ 下 SERVICE-SNAPSHOT.json、REQUEST-f2010a82-SUMMARY.json、REQUEST-f2010a82-REVIEW.json、LOG-SNAPSHOT-MANIFEST.json。
5. /mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/ARTIFACT-RESULT.json、BUILD-RESULT.json、cpu-planner/RESULT.json、cpu-sanitized/RESULT.json、MASTER-ORIGIN-REVIEW.json；/mnt/nvme/LLM/0925/logs/feature-gpu5-9-c1-4k-20261021T064213882437Z/FINAL-RESULT.json、CONCURRENCY-REVIEW.json、RUNTIME-ANALYSIS.json。

唯一源码 /mnt/nvme/LLM/0925/fastllm；开发分支feat/inference-per-second-status-20261020。最新代码84af52607011ae7b05452725c9d20e58a795295f；文档HEAD看git log。master必须仍5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d，不合并/push。57项evidence/ple-ssd-20261001历史删除未暂存，不恢复/暂存/reset/clean。后续新构建默认-j30，显式SM75；原已跑构建按原配置完成，不中断。

**尚未修好。** 最新文本请求fastllm-Qwen3.8-27B-FP8-27038c5e9cd249059c94bcc5f2010a82，PID5613，2365输入、media_spans0、MISS，10:49:45Z到2048后长停，后来只到2304；最后10:51:09.664Z仍prefill/nativeactive/L1busy/GPUmax0。固定快照内无request_finished/native_closed。旧PID已消失，没拿到热点PC/实时栈；不能把它与4K多模态混为一个请求，也不能用306ms快照解释86秒故障。

当前最后观察API36371/显示36372、8080/GPU0–4，运行旧build/debug-evidence-repair-20261020-r1/production，旧库SHA d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d；不是master或新修复。日志/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-20261021T104120561036383Z。同log目录含5613和后来36371，请按PID/时间分run；接手必须重新查。旧51097(master)、299295(5–9计时版)已不在，18081无监听，最近5–9空闲。助手未执行这些现场切换，来源不推断。监控均已结束，不声称后台每5秒/200ms监控。

最新修复包 /mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/production；库SHA de5a618203346d0ab8919a41928fe2e75a12bbfda747818272c4f6b3fd6fc1a9。84af5260只把线性状态D2H快照按设备通过已有MultiCUDAworker并行，仍全部完成才发布；同token边界/所有权/检查点/格式/速度公式保留。CPU实际planner与ASan/UBSan通过，18:50:51(+08)SM75/-j30完整构建成功，18:54:53包166文件/5ABI/.debug_line/ldd核验通过。**未部署、模型请求0、GPU正确性/性能和长卡死未验收**。构建前pgrep正则失败及v3strip保护断言失败原样保留；v4定向纠正后才实际构建，不能包装首次全通过。

既有GPU两侧4K：5–9计时版1346.692tokens/s，0–4master1257.450，均4096输入/256输出/MISS。计时版target2266.562ms、draft312.335ms、checkpoint306.425ms，快照窗采样目标卡0–1%；SSD写盘后台，快照准备同步。master源码已有串行快照、master实测也有0–100%；不是69e计时新增。但全部长停顿根因和新增诊断回退仍未排除。

该实验不是严格A/B：助手两请求顺序并发1，但0–4另有用户请求2687f35c…6b7942b覆盖candidate全11.014秒，漏查master活跃请求已记录；实际全局单并发未满足。卡组、输入片段、视觉冷热、时钟也不同。FINAL-RESULT与CONCURRENCY-REVIEW优先，旧功能passed不等性能passed。监控14:50:34(+08)正常结束，1431行，200ms是请求间隔，实际GPU5中位约349ms，NVML窗口非瞬时。

不据旧批准自动部署84af或再发请求。用户要求先看完整部署命令确认后再部署，仍有效；待审未执行脚本/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/DEPLOY-COMMAND-FOR-REVIEW.sh。后续若获准仍GPU5–9/18081、逻辑TP0–3/draft4，0–4保留对照且当前非master，SSD20261020/debug/cachedebug/DIRECT_IO0/中文user/原参数不改，单并发4K、冻结输入与实际缓存状态/预算，不自动递增或重跑。每个动作先logs/actions.jsonl+fsync；build/logs/测试/SSD四目录边界保持。禁止147K/256K定位长跑，先T0/T1。旧SSD20261019差异已关闭，不重开/重建/清理。

旧135K卡死/取消native不退/缓存失效/长期泄漏/并发/性能回退/客户端SSE分歧全部仍开放。用户还有其他BUG待修，先准确汇报当前缺口，不能把CPU/build/ready或一次4K成功说成全部根治。阶段中文本地Git、EXPERIENCE和交接即时更新。


必须额外全文读取 /mnt/nvme/LLM/0925/fastllm/docs/snapshot-copy-repair-operations-20261021.md：里面已经写有最新新包GPU5–9/18081完整部署命令、master0–4完整历史/可审阅命令、原始输入/JSON/token清单和SHA、CPU输入构造/SSE/监控脚本、精确CMake参数。不要向用户再索要本机已有数据、模型路径或部署命令；先读清单并本地核对。历史脚本含已失效PID，必须在新日志目录按当前现场适配，不能原样执行。当前0–4不是master，不擅自替换。
