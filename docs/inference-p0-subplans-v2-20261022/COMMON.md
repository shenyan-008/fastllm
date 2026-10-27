> **当前支持三路并行（不取消原窗口）**：原执行AI继续作为A=唯一native源码写入者+总集成，新增B=oracle/probe、C=runner/计划，各自在独占logs RUN工作。按[并行派工](/mnt/nvme/LLM/0925/logs/p0-s04-parallel-dispatch-20261022T150013Z-e86e432b/PARALLEL-DISPATCH.md)和[字段合同](/mnt/nvme/LLM/0925/logs/p0-s04-parallel-dispatch-20261022T150013Z-e86e432b/OBSERVATION-FIELDS.contract.v1.json)交文件+SHA，B/C不能改共享源码/构建；最终merge/SM75 jobs30/实际Data CPU由A串行。普通错误自行修复，仅已有硬停/完成到runtime授权边界交主审。原任务继续，GPU/服务/模型/SSD运行权限不增加。

> **最新补证主审门禁**：S03已由真实0/0执行与30/30 CPU正式接受；runner A=0/B=1修复接受，旧包不再重测。S04尚缺五项观测并存在oracle漏判，不能授权即跑。原执行AI在同一会话按[限定连续观测工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-supp-main-review-20261022T144307Z-073a9780/OBSERVABILITY-CONTINUOUS-WORK-ORDER.md)完成本功能最小观测→CPU负例→源变更后SM75增量/CPU→新计划，不逐卡等主审；该范围早已授权。实际GPU/服务/模型/SSD/生产仍未授权。文件与SHA是唯一交接依据，下方旧阶段横幅保留历史。

> **最新 R3 主审续接（覆盖下方旧阶段状态）**：S02-R3 源码/CPU协议范围接受；已核最终SM75包与30/30 CPU原始输出。S03仅补真实执行before/after/exit，S04修runner开关传递与具体计划，原子AI在同一会话按[续接工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-main-review-20261022T134040Z-087d914f/CONTINUE-WORK-ORDER.md)连续完成，不逐项等主审。原runner会剥掉FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC，须CPU检查effective env off/on。GPU/服务/模型/SSD运行仍未授权；文件与SHA为唯一交接依据。

> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

# V2公共执行与验收合同

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

本包只拆方案，未执行任何子卡。25张主线、4张可选F5、3张按需工单；每张都有独立plan和prompt。用户一次只派一张，完成/失败/缺证就停止，不自动继续下一张。完整编号必须写V2-S01等，旧S00–S17不是同一套编号，原件保留。

## 1. 起点与证据

R0工具6+37项CPU通过，现有analyzer/probe/guard SHA与收据核对；旧R1/T0只有START，无完成收据。所有权模型、真实Data、构建、CUDA、性能、生产验收分层，不能互代。当前PID/HEAD/显存是时间快照，接手重查，不从旧“5–9空闲”推批准。

工作区/mnt/nvme/LLM/0925，源码fastllm；原五native差异和57项历史删除不得覆盖/reset/clean/stash/批量暂存。无需重跑已证实的13.2133668%/80片GPU9归属/4MiB/既有peer/探针取消机制调研。

## 2. 一张卡的调度规则

1. 用户只派本卡时只做本卡。source卡允许本功能源码/测试源码/静态检查，不编译；build卡允许显式SM75新目录构建与无CUDA初始化CPU测试，不改功能源码；runtime卡需明确本次服务/请求/GPU授权，不以文档模板或env标志替代用户批准。已有明确授权不重复问。
2. 用户若只说审查就只读；若说执行本张build/runtime卡且明确其范围，按本卡范围行动，不扩大到生产/下一卡。当前拆分任务不执行任何卡。
3. 每卡新排他RUN，复制已有audit_exec.py，所有读取/修改/测试先actions fsync，失败停止相关动作；完整命令/参数/环境/stdout/stderr/退出码保存。runner没有替你完成实机GPU/BUILD/env/输入/停止条件收据，必须单独写齐。
4. 每卡读取上游RESULT.json及SHA，核源码/包/输入完全绑定。HEAD不足：现工作区dirty，要记录实际参与构建源码文件清单/SHA、git diff及本卡allowlist前后SHA。改源或工具影响结论时相关下游收据标STALE，原文件不重写。
5. source失败改本source卡新revision；build失败退该source或配置问题卡；runtime失败不当场改源码。修改后重新source→build→short，用户请求上限已用尽不能换RUN无限重试。

## 3. 状态与“通过”

| 状态 | 唯一证明范围 |
|---|---|
| PASS_CPU | 指定CPU模型全部必需case与故障反例通过，不证明真实Data/CUDA |
| SOURCE_READY | 本卡源码/静态合同/待编译回归已交付，不冒充编译成功 |
| PASS_BUILD | 指定源码摘要新包构建成功，真实CPU target实际通过，绑定SO全SHA |
| PASS_SHORT_CORRECTNESS | 列明短场景正确性/预算/收尾通过，不等性能/全矩阵 |
| PASS_INTEGRATION | 固定组合完整冻结矩阵正确性与并发证据通过 |
| PASS_DIAGNOSTIC | 诊断有直接证据，不代表优化通过 |
| PASS_DECISION / NO_CHANGE_APPROVED | 产品决策或维持现状，不算性能收益 |
| EVIDENCE_COLLECTED | 补证数据已产出，必须回父诊断重新判断 |
| SKIPPED_BY_DIAGNOSTIC | 有上游有据NO_CHANGE而明确跳过；不是PASS |
| FINAL_PASS | 唯一100K四卡分别每秒及尾段≥95%且正确性/资源全过 |
| DELIVERY_READY | 交付材料可审，生产仍未部署/未验收 |
| FAIL / FINAL_FAIL / BLOCKED_EVIDENCE / NOT_AUTHORIZED / STALE | 不放行依赖该结果的后卡 |

每个必需case必须PASS，无未说明SKIP/NOT_RUN；失败/缺证保留原文，不能将预期/计划/START/HTTP200/ready/DONE当通过。PERF_OBSERVED另字段记录单对实测差值；只跑off/on一对不宣称统计非劣性。无改善/变慢如实写adopt=false，后续组合不自动启用。

## 4. 请求、内存与最终硬门槛

- 每卡/每次明确批准的16K总上限2，off1+on1即用尽；失败/取消也算。不是整个项目只许两条，但也不能换RUN/新revision自动续批。短卡总请求≤10（含≤2条16K，其余prompt≤4096）；S22并发综合最多24条且全≤4096，无16K/100K；S24只一条100K、其余请求0。
- 实机先写逐case执行计划、确切request/context/decode cap/输入hash/缓存状态/停止条件；若既定预算覆盖不了全部必需case，先补充有界计划和用户授权，不能删case假装全过。
- pinned设计上限进程128MiB、lease≤2/单lease≤64MiB；F1b每model未完成generation≤2（排队+执行）。这些是设计硬限，不是已实测余量。target/draft/hidden/KV/SSD强引用/新旧同时存活全部计峰值，MAX_RECORDS不是进程上限。
- 最终预填窗口first chunk_begin→last checkpoint_end，first begin锚定每秒，kernel裁窗区间并集，四target物理GPU5–8分别每秒busy≥95%，尾段按实际分母同判，不删首尾、不用NVML/四卡平均。视觉/decode单列。idle8%/copy10ms/gap100ms仅诊断值不替代95%。
- 完整块2048不改4096；只有最后不足块记实际。100K只最终一次，失败先T0/T1，不能直接重跑长请求；未来再验只能重新明确批准并保留原失败。

## 5. 工具、目录和命令合同

所有编译/临时产物在build新命名目录，日志logs，实机输入测试，缓存SSD。停止只能当前监听PID+完整命令+CVD+RUN/starttime身份确认后精确一次SIGTERM，超时不补信号；guard只有CPU通过，实际运行仍需核验。生产0–4/8080不在任何卡自动运行范围；S25也只是review交付。

待每张source/cpu卡实现自己的acceptance.py；这是本包规定的未来测试入口，**目前不存在，不能照抄当已有工具**。它必须复用生产helper或明确CPU模型边界，实现 --suite ID --json-output PATH，必需case失败/缺项非零，输出逐caseexpected/actual/evidence，不可空脚本exit0。

```bash
: "${TASK_RUN:?先建立本卡新logs RUN并复制audit_exec.py}"
python3 -B "$TASK_RUN/audit_exec.py" --label card-cpu -- python3 -B "$TASK_RUN/acceptance.py" --suite CARD_ID --json-output "$TASK_RUN/ACCEPTANCE.json"
```

source卡的CMake target为本卡要求新建的未来接口，不是现在已有。 每张source卡必须新增/扩展明确的CMake选项FASTLLM_P0_CPU_REGRESSIONS（默认OFF）来注册本包回归target；build卡配置时显式-DFASTLLM_P0_CPU_REGRESSIONS=ON，其余选项按既有配置。这个选项本次也尚未实现，不可声称现在可直接构建。build卡真正执行前验证目标已由上游实现；所有新构建显式75/parallel30/单构建，配置全量见当前handoff§6；保存job30与负载。CPU native target必须实际使用生产helper/Data/PageCache，CUDA初始化被可计数stub拒绝，不能运行名字像CPU但实际上会启动GPU的test。

输入16K：测试/master-anchor-mm-20261021T2000Z/16k/request-16k-image3.json，2525498B，SHA0e3fb7ebab627768d81c72e8945f01985bae05b2817540c2284d105100227253；100K：测试/p0-fix-100k/request-100k.json，2896516B，SHA74f0518e609f2113a3ca227343abc67c68b60050462e95a1d0ce2a37b40b553e。压缩T1若另建输入，必须在测试下从已有来源派生，先记源/范围/解析与新hash，prompt token上限事先CPU核验。不能用其他路径同类输入替代。

现有analyzer：logs/deploy-20261022/analyze_run.py，SHA92a07b20c5f4554f90750e9b184ef7d8ad0133e9d35d92d78db54989cfa5da5c；probe两份SHAf2176b62f2ebc2d9513d7654179cca7cf14a8c7628125dcb2212e40675862153；ops_runtime SHAcd1ae38983492506a070d25daa87ca1b3fb85ea556dcd0cfcdc25fb3a664f04c。SQLite只读mode=ro&immutable=1，旧日志/rep/JSON不覆盖。

## 6. 必须交付的收据

每卡RESULT.json按templates/receipt.schema.json写，绑定package=V2、card/revision、upstream路径+SHA、源码输入摘要/变更allowlist前后SHA/diff、实际命令/env/日志/exit、测试case、资源收尾、请求计数、next-card输入。build额外BUILD-RECEIPT.json，runtime额外EXECUTION-PLAN/SHORT-RECEIPT，diagnostic额外EVIDENCE/decision。空模板不是收据，字段未测写null+reason而非0/PASS。最终对用户只报告本卡做了什么、证据、未做什么和推荐下一卡，不自动执行。

## 7. 派卡前的结果核对清单

- CPU卡检查实际执行的逐case结果与原始退出码，不只看RESULT.status文字；SOURCE_READY不放行GPU，必须经过对应build和真实CPU回归。
- BUILD-RECEIPT必须有cpu_regressions全部通过、cuda_initialization_calls=0、actual_source_manifest_sha256和实际library_sha256；任何一项缺失不允许PASS_BUILD。
- SHORT-RECEIPT必须列scenario_matrix所有case及统计分母、16K/总请求实际消耗、loaded_library_sha256、CUDA真实事件证据；预算内未覆盖case→NOT_RUN而非删掉。
- S23为最终资格的硬门：同最终包短轨迹四target卡每秒和尾段≥95%且S22全部通过，才可FINAL_ELIGIBLE。仅“预期能过”不得进入S24。
- S14无修改结论须decision=NO_CHANGE_JUSTIFIED且status=PASS_DIAGNOSTIC；S15–17各有SKIPPED_BY_DIAGNOSTIC结果引用该SHA，再由S13已接受package前进，不接受只有一句“不需要”。
- E03 diagnostic mode的本卡正常完成状态是EVIDENCE_COLLECTED（不写PASS_SHORT_CORRECTNESS），repair mode才按普通short条件。两mode都回父卡裁决。

## 8. 最终资格和内容oracle不是自动完成

S23.status=PASS_DIAGNOSTIC与final_eligible是正交字段；可以查明热点但仍false。资格true必须S22及同最终source/package、adopt开关集合和相关配置的短轨迹全部达95%。S24运行前还须可信实际oracle文件/来源/适用范围/预冻结SHA；旧100K DONE/finished不等内容gold，缺对照则阻断，禁止用第二条100K偷偷制gold。
receipt.schema仅结构模板，不是各卡语义验收器。acceptance.py须检查本卡必需ID全集/选中分支、输入/包/开关绑定、实际预算与原始证据；不能填status文字就通过。S25即使交付失败材料也要release_eligible=false，不因DELIVERY_READY误导可上线。

## 9. 文件是主AI/子AI/跨窗口交接的唯一桥梁（强制）

根目录和源码目录AGENTS.md已写入同一规则。所有实现、测试、失败、报告、主审决定实时落盘，以绝对路径+SHA互相引用；聊天、自评、记忆、工具窗口输出和START声明不构成交付。子AI最终聊天只给HANDOFF-INDEX绝对路径和SHA，不用聊天补缺失结果。

每次独立RUN/revision，修改前后SHA/diff、完整命令/env/输入、raw stdout/stderr/exit、每case expected/actual/oracle/事件序列、双重余额/峰值、失败/未测/资源未收尾状态全部入文件，动作前fsync；失败保留，旧证据不覆盖/补造。接收AI必须先核清单和全部必需文件SHA/门禁/原始结果；缺证/失配不能放行。

S01当前状态REVIEW_REJECTED_NEEDS_FIX，旧RESULT自评PASS_CPU不够。revision2按S01-REVISION2-WORK-ORDER.md及其引用REPORT-CONTRACT固定A–H格式，至少28case/6negative、两次独立进程、全量原始文件。子AI不能自行写ALLOW_S02；主审另RUN保存REVIEW-DECISION，绑定新版RESULT/ACCEPTANCE/源码SHA后才可放行。所有后卡必须同时核自评收据与适用的主审闸门，不能只读status字符串。
