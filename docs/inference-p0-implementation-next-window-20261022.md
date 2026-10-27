> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

# 新窗口实施提示词：方案已先修正落盘，从R1/T0接手（2026-10-22）

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **S01 revision2主审结果：仍未放行S02。** 超时保活已通过，但oracle仍漏报Ready时间顺序、重复accepted copy_id、terminal-before-acceptance；RESULT/manifest还有合同缺项。下一步只执行[R3修正提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/R3-REPAIR-PROMPT.md)，文件是唯一交接依据；主审新ALLOW_S02决定之前禁止S02。

> **S01复审修正：** revision1有测试产物但主审发现超时提前释放及oracle漏检，PASS_CPU不成立；S02禁止开始。下一步只按[V2-S01 revision2详细工单](inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)修CPU模型。报告/原始事件/收据必须落盘，文件为唯一交接依据，主审独立文件ALLOW_S02才放行。下方“R1未实现/只有START”是修正前历史，不再代表现状。

> **逐卡派工更新（V2）**：[V2逐卡实施总入口](inference-p0-subplans-v2-20261022.md)，25主线+4可选F5+3补证卡；每卡独立plan/prompt/实现/硬验收/回退/收据。用户一次只派一张，做完就停；当前从V2-S01开始，不自动在同窗口推进全部F1–F5。旧S00–S17与V2编号不能混用，原件保留。本次只拆文档，未执行卡。

你是实施者。用户已要求“先把方案修正并落盘，然后才开始实施”，现在把本提示交给你继续源码和CPU实施。方案已经先修正落盘，不要重复询问是否允许已授权的源码修正，也不要停留在泛泛审查。先只读核对现场与收据，创建自己的新RUN，从尚未完成的R1/T0开始，满足门禁后单项实施F1a。

本提示承接源码和CPU验证，不自动包含构建、服务启停/部署、模型请求或GPU实验。若新窗口用户已明确授权其中动作，按该授权执行，不重复索取；不能复用历史运行权限。生产0–4/8080由用户维护。当前窗口已转向文档交接，没有后台R1/T0测试在替你继续。

## 1. 按顺序读取

cwd=/mnt/nvme/LLM/0925；源码仓库=/mnt/nvme/LLM/0925/fastllm。

1. `fastllm/docs/inference-p0-handoff-20261022.md`，重点§2.0、§4.1–4.2、§10。
2. `fastllm/docs/inference-p0-fix-plan-20261022.md`，重点R0–R5和§9阶段映射。
3. `fastllm/docs/inference-p0-implementation-design-20261022.md`，重点§3、§9–10。
4. `logs/p0-review-corrections-20261022T013228Z/review-report.md`；P/H行号指同目录original-documents冻结原文，不指当前更新文档。
5. `logs/p0-implementation-handoff-20261022T022816Z/`的IMPLEMENTATION-STATE.json、LIVE-SNAPSHOT.json、EXISTING-VALIDATION-VERIFIED.json、HANDOFF-MANIFEST.json、DOCUMENT-VALIDATION.json。
6. 涉及运行时再读`logs/deploy-20261022/README.md`和`fastllm/docs/request-observability-contract-20261016.md`。review-prompt是只读审查入口，不是本轮实施入口。

旧20261021交接、旧08:05提示词、AGENTS旧状态横幅均为历史；项目强制规则继续有效。

## 2. 已完成与真实停点

- 先修方案再实施检查点：`logs/p0-review-corrections-20261022T013228Z/PLAN-CORRECTION-CHECKPOINT-r3.json`，10:16:30+08成功；旧SHA只对应当时版本，本次更新文档核最新HANDOFF-MANIFEST，不覆盖旧收据。
- 分析器6项CPU通过：同目录cpu-analysis-receipt.json、test_analyze_run_cpu.py、reproduce-analysis.sql。
- probe/执行guard最终37项CPU mock通过、0失败0错误：SCRIPT-VALIDATION-final-r2.json、probe_correctness_test.py；另有4 Python AST、6 shell语法通过，更早36项阶段有6个dry-run。所有旧失败保留。
- 本次15项脚本/fixture/原证据SHA与通过收据相符，没有因文档修改重复跑测试。
- **R1/T0未实现、未运行，没有通过收据。** IMPLEMENTATION-R1-T0-START.json只是阶段声明；上一轮委派遭模型容量失败，未产生测试源码。43项是工具测试，不是F1所有权、真实Data集成或CUDA流序证明。
- F1a/F1b/F2/F3/F4/F5原生优化均未开始，无新SO、新构建、新部署/启停、模型/GPU运行或改后性能数字。下一步从R1/T0开始，不重做无漂移的R0，也不跳过T0直接CUDA大改。
- 分支feat/inference-per-second-status-20261020；HEAD a9885d6f0ca2b3ae01c4726c805c988815f97b9d；master 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d。
- 原有五个未提交native文件是之前async metadata改动：include/fastllm.h、include/models/basellm.h、include/utils/checkpoint_trace.h、src/fastllm.cpp、src/models/basellm.cpp。不要覆盖或当作你的新增。Qwen源码SHA为6ca8e27a92f870514e62259f387d73bd66afcc34ca507ca324dcbcf4c850d3b7。
- 57项evidence/ple-ssd-20261001历史删除保留，不reset/clean/stash/批量暂存；本轮不要求commit/push。

## 3. 现场与产物，必须带时间使用

10:29:57+08只读采样：8080监听PID199343，CVD0–4、draft逻辑4、ASYNC_L1_PUBLISH=1、debug；18081无监听；GPU0–4显存15733/15679/15679/15679/5421MiB，5–9均0。旧PID166493/6591和约1.9GiB余量已过期，变化原因未调查，不归责本窗口。每次动作前重核，不能用文档PID直接停服务，也不能从5–9空闲推定获准运行。

实际maps库：`build/async-publish-20261022T0730Z/production/tools/ftllm/libfastllm_tools.so`，171833576B，SHA256：
`632872ac2b263897d68cef7d02943ba9b50ca54a6d1057a1d45c3db9790b952f`。
回退备选：`build/quiet-idle-20261021T2225Z/production/tools/ftllm/libfastllm_tools.so`，SHA：
`26bd43c2ac5c7ee029a80032b95eb85f4ff9fe0be8616e33e4ce56b0e0ec3eac`。
这些是历史运行包，不是F1–F5新优化包；包存在/CPU通过/ready/HTTP200都不等性能和生产验收。

## 4. 必须承接的审查纠错

1. 完整预填窗10.114278561s，busy8.777841832s，idle1.336436729s=13.213366835%；旧12.3%漏首尾90.448359ms。七边界992.643900ms；其他>1ms gap24次139.659060ms、≤1ms113.685410ms、首15.658174/尾74.790185ms互斥归位。
2. 80×524032B D2H是GPU9五层K/V八头草稿compact快照39.98046875MiB，不是GPU5的81片target。89 API36.484099ms含8192B H2D等待22.822444ms，不能再加同期draft22ms。
3. 十次cudaMemcpy2D各搬真实4MiB D2D，必须保留旧KV。F2容量2080→4160是强匹配候选，唯一调用栈归属未证；不得删copy或宣称host arena自然解决CUDA分配。
4. 五个20MiB是五个feature，不是设备；wrapper已探测并尝试peer，五peer API共0.666481ms。支持能力/同switch与实际物理路径分开，不能重复实现现有peer再报收益。
5. 100K这一条89.27s/101508输入/256输出、server status=ok，只证明该流完成。50profile可跨断行恢复（49×2048+尾1156），45只是单行完整数。没有同窗NVML，不断言系统性高估。
6. 中间块不猜词，但checkpoint要求draft.committedTokens==currentLen；F1b/F4必须target与draft同generation联合冻结发布，不能只在decode前join。
7. F5现参数16→32且chunk2048不变不会降频；默认不改频率。没有实测不承诺8–10ms/2ms或改后idle。

## 5. 首个实施任务与门槛

先R1/T0，再R2/D1/F1a；F2和后续项不混改。不需从零重做全部调研，缺证做定点补齐。

R1/T0：在新RUN实现能证伪生命周期设计的CPU模型，覆盖8个不同generation旧hash不变、慢消费者、producer/freeze/copy乱序、lease/字节/队列上限、copy/入队异常、early return、abort、restore替换、request removal、flush、destructor/shutdown。未ready不发布，在途buffer不复用，owner/deleter恰好一次，取消安全收尾，pending最终0，无锁内join。至少加入能让错误实现失败的反例，不写镜像实现的空测试。CPU模型通过只证明模型合同，不冒充CUDA依赖或峰值验证。

F1a：qwen3_5.cpp:10914–10932→CompactTensor:5235–5293。收集10个KV张量80个有效head区间，保留真实stride/dtype/layout；有界pinned staging（设计上限进程128MiB、2lease、每lease64MiB，集成时核预算），producer-ready→copy stream等待→逐head async→一次join→CPU复制至snapshot普通Data自有new[]内存。pinned slice不得直接赋给delete[]型Data.cpuData。新开关默认off，保留同步物化/同步checkpoint和target原路径；本阶段不做后台跨块重叠。

每次源改动前记录hash/diff并保护原五文件差异。R1通过后继续已授权的F1a源码/CPU集成验证，无需再问一次是否允许；若发现必需条件缺失，具体修正设计落盘后再改源码。源码/CPU/构建/CUDA/性能/生产状态分别报告，未做写未做。

## 6. 从第一条命令开始留痕，创建自己的新RUN

下面bootstrap由现有runner先记录，无GPU/服务/请求：

```bash
python3 -B /mnt/nvme/LLM/0925/logs/p0-implementation-handoff-20261022T022816Z/audit_exec.py --label next-window-bootstrap -- python3 -B - <<'PYBOOT'
from pathlib import Path
import datetime, uuid, os, json
root = Path('/mnt/nvme/LLM/0925')
source = root / 'logs/p0-implementation-handoff-20261022T022816Z/audit_exec.py'
run = root / 'logs' / ('p0-f1a-implementation-' + datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ') + '-' + uuid.uuid4().hex[:8])
run.mkdir(exist_ok=False)
with (run / 'audit_exec.py').open('xb') as f:
    f.write(source.read_bytes()); f.flush(); os.fsync(f.fileno())
claim = {'phase': 'R1/T0', 'status': 'not_completed', 'source_handoff': 'logs/p0-implementation-handoff-20261022T022816Z', 'native_f1a_started': False, 'builds': 0, 'service_actions': 0, 'model_or_gpu_requests': 0}
with (run / 'HANDOFF-CLAIM.json').open('x') as f:
    json.dump(claim, f, indent=2); f.write('\n'); f.flush(); os.fsync(f.fileno())
print(json.dumps({'run': str(run), 'runner': str(run / 'audit_exec.py')}))
PYBOOT
```

使用stdout实际返回的runner路径，不猜时间戳。随后所有读取/修改/测试通过新runner的`--label ... -- <真实命令>`，它先写logs/actions.jsonl与新RUN/actions并fsync，保存stdout/stderr/真实退出码。源/测试若产生编译或临时产物只进build新目录，输出进新logs RUN；不覆盖旧收据。runner不代替实机动作的GPU/BUILD/env/输入SHA/停止条件和资源收尾记录。

现有工具SHA：analyze_run.py为92a07b20c5f4554f90750e9b184ef7d8ad0133e9d35d92d78db54989cfa5da5c；两probe为f2176b62f2ebc2d9513d7654179cca7cf14a8c7628125dcb2212e40675862153；ops_runtime.py为cd1ae38983492506a070d25daa87ca1b3fb85ea556dcd0cfcdc25fb3a664f04c。只有改动/失败/新疑点才重复相关检查。

必要时用新runner记录下列离线命令（只读旧轨迹，不重跑GPU）：

```text
python3 -B /mnt/nvme/LLM/0925/logs/deploy-20261022/analyze_run.py /mnt/nvme/LLM/0925/logs/p0-nsys-16k-20261022-c --sqlite /mnt/nvme/LLM/0925/logs/p0-nsys-16k-20261022-c/nsys-16k.sqlite
```

SQLite只读mode=ro&immutable=1，JSON输出用自己的新路径。旧probe_correctness_test.py把mock目录写死旧RUN，未来若要重跑，先在新RUN复制并改fixture输出目录、记录这项夹具调整与SHA，不回填旧结果。

## 7. 后续运行和构建规则

当前不构建或实机。用户后续批准构建时：build下全新命名目录、显式SM75（-DCMAKE_CUDA_ARCHITECTURES=75）、--parallel 30 --target fastllm_tools、同目录单构建。完整配置见handoff§6；先查已有构建并记录命令/负载/job30，保留stdout/stderr、退出码、完成标志/error数、cache和SO全SHA。失败不叠构建，不沿用36线程或全架构。

获准模型请求后，跑前判能否T0/T1前移，确需GPU定位限16K、完整块2048。实机输入只从测试且前置记录路径/大小/mtime/SHA/解析与范围：

- 16K：/mnt/nvme/LLM/0925/测试/master-anchor-mm-20261021T2000Z/16k/request-16k-image3.json，2525498B，SHA0e3fb7ebab627768d81c72e8945f01985bae05b2817540c2284d105100227253。
- 100K：/mnt/nvme/LLM/0925/测试/p0-fix-100k/request-100k.json，2896516B，SHA74f0518e609f2113a3ca227343abc67c68b60050462e95a1d0ce2a37b40b553e。只最终验收一次；失败回T0/T1，不直接重跑长请求。

目录边界：构建build、日志logs、实机输入测试、缓存SSD；原始SQLite/rep/server/probe结果和失败不覆盖。新RUN/SSD/tag排他，禁nsys强制覆盖；不读取/清理生产control.log调试。

停止必须监听PID+完整ftllm/model命令+CVD+RUN/starttime身份核验，精确身份一次SIGTERM，无pgrep/killall，无超时补信号。probe总deadline/readtimeout/error+[DONE]、ready前cleanup与重复SIGTERM guard仅CPU验证，实机闭环未验。终端/日志文案英文，用户/模型数据原文；debug/raw完整，user只投影，加载透传，ANSI只终端。

最终性能口径不降：first chunk begin→last checkpoint end，first begin锚定逐秒，kernel busy为裁窗并集，GPU5–8逐卡每完整秒≥95%，尾段实际分母同判，视觉/decode单列，不用平均或别的窗口NVML替代。

## 8. 本阶段交付

在新RUN保存actions、R1/T0源码/失败反例/真实输出/完成收据、改前后diff和SHA、F1a修改与CPU集成结果、未决门禁。更新handoff/方案/设计，交接写做到哪、开关是否真实存在、哪些验证未做。不得只写“开始”或“理论安全”；无GPU证据不称性能达标。先真正完成R1/T0，再推进F1a。
