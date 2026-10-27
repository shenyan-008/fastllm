> **当前支持三路并行（不取消原窗口）**：原执行AI继续作为A=唯一native源码写入者+总集成，新增B=oracle/probe、C=runner/计划，各自在独占logs RUN工作。按[并行派工](/mnt/nvme/LLM/0925/logs/p0-s04-parallel-dispatch-20261022T150013Z-e86e432b/PARALLEL-DISPATCH.md)和[字段合同](/mnt/nvme/LLM/0925/logs/p0-s04-parallel-dispatch-20261022T150013Z-e86e432b/OBSERVATION-FIELDS.contract.v1.json)交文件+SHA，B/C不能改共享源码/构建；最终merge/SM75 jobs30/实际Data CPU由A串行。普通错误自行修复，仅已有硬停/完成到runtime授权边界交主审。原任务继续，GPU/服务/模型/SSD运行权限不增加。

> **最新补证主审门禁**：S03已由真实0/0执行与30/30 CPU正式接受；runner A=0/B=1修复接受，旧包不再重测。S04尚缺五项观测并存在oracle漏判，不能授权即跑。原执行AI在同一会话按[限定连续观测工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-supp-main-review-20261022T144307Z-073a9780/OBSERVABILITY-CONTINUOUS-WORK-ORDER.md)完成本功能最小观测→CPU负例→源变更后SM75增量/CPU→新计划，不逐卡等主审；该范围早已授权。实际GPU/服务/模型/SSD/生产仍未授权。文件与SHA是唯一交接依据，下方旧阶段横幅保留历史。

> **最新 R3 主审续接（覆盖下方旧阶段状态）**：S02-R3 源码/CPU协议范围接受；已核最终SM75包与30/30 CPU原始输出。S03仅补真实执行before/after/exit，S04修runner开关传递与具体计划，原子AI在同一会话按[续接工单](/mnt/nvme/LLM/0925/logs/p0-s02-r3-main-review-20261022T134040Z-087d914f/CONTINUE-WORK-ORDER.md)连续完成，不逐项等主审。原runner会剥掉FASTLLM_SNAPSHOT_COPY_BATCHED_ASYNC，须CPU检查effective env off/on。GPU/服务/模型/SSD运行仍未授权；文件与SHA为唯一交接依据。

> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

# P0逐卡实施总调度：V2详细版

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **当前门禁：S01 revision1主审不通过，S02未放行。** 原22case/5负例有产物且复跑通过，但超时反例违反在途资源安全。下一步只执行[S01 revision2工单](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/S01-R2-WORK-ORDER.md)，严格按[固定汇报合同](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/REPORT-CONTRACT.md)落盘，文件是唯一交接桥梁。旧“未实现/只有START”仅为此前历史；修正后还须主审独立落盘ALLOW_S02。

**已经拆分落盘；本包没有执行任何子方案。** 25张主线卡、4张可选F5卡、3张按需补证/修复卡，共32张，每张各有实施方案和可复制引导提示词。旧目录inference-p0-subplans-20261022下S00–S17原件保留，V2采用新编号，务必说“V2-S01”，不要只说旧S01。

## 怎么使用

1. 从[公共合同](COMMON.md)和[V2-S01方案](plans/S01.md)开始；本包把接管核验纳入每张卡，不必重复另跑S00。R0工具43项已通过不等R1已做。
2. 给一个AI复制[本卡prompt](prompts/S01.md)，说“只执行V2-S01，完成就交接”。每卡独立RUN和RESULT，用户一次只派一张。
3. 读上一卡的RESULT及SHA，满足其类型门禁才派下一张。source→build→short分开；不能让一位AI自行连做全部。
4. S05/F2唯一归属不足用BLOCKED_EVIDENCE，按需E01/02/03拿证据再回父卡；S14/F3有据无需改用NO_CHANGE_JUSTIFIED，S15–17明确跳过；不能用未知假装无需优化。
5. 可选O01–O04默认不执行，只有用户产品批准独立频率才进入；若启用须重新综合验证。S23只诊断，不顺手修；需要修复先独立E实例工单。
6. 当前只准备文档，任何实际构建/服务/GPU请求须遵循本卡和当轮授权；生产不在本包运行范围，S25只交付审查命令。

## 主线阶段

- S01 CPU所有权模型；S02–04 F1a源码→构建CPU→短验。
- S05归属；S06–08 F2源码→构建CPU→短验。
- S09–10先实现并编译验收冻结/page lease/关闭基础；S11–13才F1b源码→构建CPU→短验。
- S14 F3路径诊断；有必要才S15–17源码→构建CPU→短验，否则有据跳过。
- S18 F4独立状态机T0；S19–21源码→构建CPU→短验。
- S22完整组合正确性/并发，S23剩余空档与资格，S24唯一100K，S25交付/生产命令审查（不部署）。

## 每张卡：怎么做、怎么测、怎么过

| 编号 | 子方案 | 必需前置 | 详细实现/验收 | 复制给AI |
|---|---|---|---|---|
| V2-S01 | R1/T0：快照所有权与故障调度模型 | 无 | [方案](plans/S01.md) | [提示词](prompts/S01.md) |
| V2-S02 | F1a：GPU9 compact-copy源码与回归源码 | S01 | [方案](plans/S02.md) | [提示词](prompts/S02.md) |
| V2-S03 | F1a：SM75新包与真实Data CPU验收 | S02 | [方案](plans/S03.md) | [提示词](prompts/S03.md) |
| V2-S04 | F1a：单项短验、复制正确性与实测 | S03 | [方案](plans/S04.md) | [提示词](prompts/S04.md) |
| V2-S05 | F2：十组扩容的直接归属诊断 | S04 | [方案](plans/S05.md) | [提示词](prompts/S05.md) |
| V2-S06 | F2：有界draft KV容量策略源码 | S05 | [方案](plans/S06.md) | [提示词](prompts/S06.md) |
| V2-S07 | F2：SM75新包与容量CPU验收 | S06 | [方案](plans/S07.md) | [提示词](prompts/S07.md) |
| V2-S08 | F2：扩容触发、分配代价与峰值短验 | S07 | [方案](plans/S08.md) | [提示词](prompts/S08.md) |
| V2-S09 | F1b基础：冻结接口、page lease和关闭协议源码 | S08 | [方案](plans/S09.md) | [提示词](prompts/S09.md) |
| V2-S10 | 冻结基础：SM75构建与page lease/关停CPU验收 | S09 | [方案](plans/S10.md) | [提示词](prompts/S10.md) |
| V2-S11 | F1b：影子槽与后台联合快照源码 | S10 | [方案](plans/S11.md) | [提示词](prompts/S11.md) |
| V2-S12 | F1b：SM75新包与异步状态CPU验收 | S11 | [方案](plans/S12.md) | [提示词](prompts/S12.md) |
| V2-S13 | F1b：联合checkpoint/影子槽短验 | S12 | [方案](plans/S13.md) | [提示词](prompts/S13.md) |
| V2-S14 | F3：已有peer路径和优化必要性诊断 | S13 | [方案](plans/S14.md) | [提示词](prompts/S14.md) |
| V2-S15 | F3条件分支：一条已证必要的传输修法 | S14 | [方案](plans/S15.md) | [提示词](prompts/S15.md) |
| V2-S16 | F3条件分支：SM75构建与传输CPU验收 | S15 | [方案](plans/S16.md) | [提示词](prompts/S16.md) |
| V2-S17 | F3条件分支：实际路径/数值短验 | S16 | [方案](plans/S17.md) | [提示词](prompts/S17.md) |
| V2-S18 | F4前置：draft lane/hidden独立状态机T0 | S17_OR_S14_NO_CHANGE | [方案](plans/S18.md) | [提示词](prompts/S18.md) |
| V2-S19 | F4：中间块draft物化旁路源码 | S18 | [方案](plans/S19.md) | [提示词](prompts/S19.md) |
| V2-S20 | F4：SM75构建与draft lane CPU验收 | S19 | [方案](plans/S20.md) | [提示词](prompts/S20.md) |
| V2-S21 | F4：target/draft重叠与首decode短验 | S20 | [方案](plans/S21.md) | [提示词](prompts/S21.md) |
| V2-S22 | 最终组合正确性、restore/flush与并发8矩阵 | S21 | [方案](plans/S22.md) | [提示词](prompts/S22.md) |
| V2-S23 | 剩余空档归因与最终验收资格诊断 | S22 | [方案](plans/S23.md) | [提示词](prompts/S23.md) |
| V2-S24 | 唯一100K最终性能与正确性验收 | S22, S23_FINAL_ELIGIBLE | [方案](plans/S24.md) | [提示词](prompts/S24.md) |
| V2-S25 | 最终交付、回退与生产命令审查 | S24 | [方案](plans/S25.md) | [提示词](prompts/S25.md) |
| V2-O01 | 可选F5：独立快照频率产品决策 | 无 | [方案](plans/O01.md) | [提示词](prompts/O01.md) |
| V2-O02 | 可选F5：与chunk解耦的频率gate源码 | O01_APPROVED | [方案](plans/O02.md) | [提示词](prompts/O02.md) |
| V2-O03 | 可选F5：SM75构建与gate CPU验收 | O02 | [方案](plans/O03.md) | [提示词](prompts/O03.md) |
| V2-O04 | 可选F5：频率/复用正确性短验 | O03 | [方案](plans/O04.md) | [提示词](prompts/O04.md) |
| V2-E01 | 按需补证/修复实例：限定源码工单 | PARENT_DIAGNOSTIC | [方案](plans/E01.md) | [提示词](prompts/E01.md) |
| V2-E02 | 按需实例：SM75构建与CPU验收 | E01 | [方案](plans/E02.md) | [提示词](prompts/E02.md) |
| V2-E03 | 按需实例：有界补证或单变量修复短验 | E02 | [方案](plans/E03.md) | [提示词](prompts/E03.md) |

## 不能混淆的通过

PASS_CPU模型、SOURCE_READY源码、PASS_BUILD包、PASS_SHORT_CORRECTNESS短正确性、PASS_INTEGRATION组合、PASS_DIAGNOSTIC诊断、FINAL_PASS唯一100K分别判定。单对PERF_OBSERVED只是实测差值，不能统计外推；没有收益adopt=false。完整状态和失败/回退见COMMON§3–4；最终四卡每秒及尾段≥95%从未降低。

每张plan含精确文件/接口、编号实施步骤、逐项验收ID、执行命令或未来入口合同、通过/失败/回退/收据，prompt重复本卡关键内容，像单次派工消息。测试源码/新CMake target均标明待实现，模板不会冒充现在已通过。

## 衔接与版本

当前方案/设计为本包技术依据，见[主方案](../inference-p0-fix-plan-20261022.md)、[设计](../inference-p0-implementation-design-20261022.md)、[交接](../inference-p0-handoff-20261022.md)。旧包SHA、输入SHA、原始13.2133668%证据和43项工具验收都保留，实际执行前核当前状态与dirty源摘要。不要沿用旧PID/显存/授权。

旧编号粗映射：旧S01→V2-S01；旧S02–05→V2-S02及S03真实CPU；旧S06→V2-S03/S04；旧S07–09→V2-S05–08；旧S10–11→V2-S09–13；旧S12→V2-S14–17；旧S13→V2-S18–21；旧S14→O01–04；旧S16→V2-S22–24；旧S17→V2-S25。旧S15/F6工具维护已在R0有收据，除工具变化/新疑点不重复跑。

本次动作与生成校验收据：logs/p0-subplans-20261022T042126Z；cards.json列全部卡且初始NOT_STARTED，templates仅收据格式。下一张是 **V2-S01**。
