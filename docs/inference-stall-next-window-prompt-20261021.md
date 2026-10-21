# 新窗口完整接续提示词（2026-10-21 14:27 +08状态）

接手 `/mnt/nvme/LLM/0925` FastLLM GPU波动、低prefill和原始空转排查。先完整读取 `fastllm/docs/inference-stall-handoff-20261021.md`（唯一完整入口）及 `fastllm/docs/prefill-gap-diagnosis-20261021.md`（本轮实际构建、4K、GPU证据、完整待审命令），再读 AGENTS/LIMITS/AGENT_HANDOFF/TASK_STATUS、根EXPERIENCE末尾记录。

先只读核对汇报，不据旧批准擅自启停、部署、清缓存或发模型请求。每个动作预先 `logs/actions.jsonl` 落盘并fsync，失败停止相关操作。后续新构建默认30 jobs（make -j30 / --parallel 30），已启动构建继续，不中断，显式SM75；build/logs/测试/SSD四目录用途保持。

当前开发分支仍 `feat/inference-per-second-status-20261020`。代码69e2576f仅补debug真实请求的target/draft/checkpoint分块host调用墙钟，不加CUDA同步，不变执行/缓存/速度公式；CPU/T0通过。新包 `build/feature-prefill-gap-20261021T053046573166Z/production`，最终库SHA `a5a3aa7722ae9fd83766c74fb7264567816a8b2246f013b3dfcf0859c7ac32f6`，14:15:04核验完成，**未部署、未实测、性能未修复**。日志 `logs/feature-prefill-gap-20261021T053046573166Z/` 下 ARTIFACT-RESULT / SYMBOL-BUILD-RESULT / CPU-RESULT 为分层收据，初版无符号库与各原失败保留，不包装首次全通过。

实际在跑是用户批准部署的新master包 `build/master-rebuild-20261021T041505274202Z/production`，源码 `5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d`，库SHA `06594ca4c456fb1510c23749b8b36f9aad6816c230a8cddcc90d8b930cd176ba`。14:27只读快照API51097/中文显示51098/launcher51095、8080归51097、maps/PYTHONPATH一致。当前日志 `logs/user-deploy-debugrepair-20261021T044933903270Z/`，GPU0–4、TP0–3/draft4、原SSD20261020和用户完整参数保持。纯master仅独立中文显示脚本沿用旧feature显示器，后端纯master；不能说已部署69e2576f。

master已按用户批准完成**一条**4K单并发图文实测，输入来自测试/3.png与GB18030 prompt.txt，实际4096输入、256输出、cached0/miss4096；HTTP200/SSE DONE/API ok，native_closed未被该master版证明。prefill3.024127802s，1354.440tokens/s；视觉3538.948ms另算；客户端首文本6.879815s、总10.960434s。用户历史1600+仅非受控参照，不下调门槛。功能passed不是性能passed。

原始证据 `logs/master-single-c1-4k-20261021T045442285711Z/` 的 INPUT-*、response.sse、gpu-utilization-raw.csv、GPU-CHRONOLOGY-REVIEW.json。200ms GPU监控有5741行，请求窗口每GPU40观察，目标0–3各0–100%。前期低值与视觉准备重叠；prefill内仍有GPU1=26%/2%低点，目标时钟1590MHz。NVML驱动窗口、逐卡顺序观察，不能充当原子瞬时值。**监控13:00:37.835已正常结束，当前未续开。**

源码已确认2048块target forward→DFlash append/proposal→同token边界checkpoint→下块，存在同步拷贝；主要耗时段及完整差额归因尚未测量，不能说唯一根因已定位或已修复。checkpoint不能后台错配target/draft边界。后续先取得新包段计时/GPU时间线，再最小单变量优化；禁止伪造100%/重写速度分母。

替换服务前按用户要求展示 `logs/feature-prefill-gap-20261021T053046573166Z/DEPLOY-COMMAND-FOR-REVIEW.sh` 全部内容，确认后才能部署。只改FASTLLM_BUILD为feature新目录，其他原参数/中文user/debug/SSD20261020不变；当前本候选未批准。若用户同时批准实测，仍一次单并发4096输入、最多256输出、90s上限，监控请求前至结束后15s，不升8K。旧输入已有缓存，先CPU准备另一个测试来源输入或如实记录复用，不清缓存/换SSD制造MISS。

master引用必须保持5aeae878；57项evidence/ple-ssd-20261001历史删除不能暂存、恢复、clean/reset。原71839/旧139495现场均为历史，原135K卡住/单CPU100%/GPU0/native取消不退证据和ledger64候选修复收据继续读完整交接；perf热点PC未获得，别假称已有。原实机两请求gate=false保留，旧额度不复用。没有OOM证据不等排除泄漏。旧SSD20261019的v4差异已关闭，不重开/重建/清理。

阶段中文本地Git、EXPERIENCE/交接即时更新，不合并master、不push、禁止147K/256K定位长跑，不据短4K通过宣称全部历史问题根治。
