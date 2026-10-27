> **当前执行方式：连续推进（用户 2026-10-22 最新指令，覆盖下方旧逐卡停点）**：原执行 AI 按[连续合同](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/CONTINUOUS-EXECUTION-CONTRACT.md)及[工单](/mnt/nvme/LLM/0925/logs/p0-s02-r2-main-review-20261022T122023Z-c9f0a41/S02-REPAIR-THEN-S03-WORK-ORDER.md)，在同一会话完成 S02 修正→静态验收→自动 S03 SM75构建/实际Data CPU回归→准备 S04 具体运行计划。普通局部源码/编译/测试/证据问题自行修复，不逐卡等待主审回复。只有合同硬停/真正受阻或授权目标完成才返回 HANDOFF_INDEX+SHA；文件仍是唯一交接依据。R2原候选需修 F01–F05，未称通过；GPU/模型请求/服务/SSD运行/生产仍需本次明确授权。旧“每卡做完停/必须主审另给ALLOW_S03”不再约束这条连续链，验收硬条件不降低。

# P0 V2：逐张交给其他AI的详细子方案

> **最新门禁：S01 revision3已独立主审通过，decision=ALLOW_S02。** [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/REVIEW-DECISION.json)（SHA `d7a9dfcb80c37cf9b018ce695661f91905207a810ca3640c54dacac8d0ea19d1`）绑定新版RESULT/两次ACCEPTANCE/CPU源码；下一步只执行[S02源码提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-TASK-PROMPT.md)并按[固定汇报合同](/mnt/nvme/LLM/0925/logs/p0-s01-r3-main-review-20261022T075524Z-87df5c24/S02-REPORT-CONTRACT.md)落盘。S02尚未实施/审查，S03构建仍未放行；S01仅抽象CPU证明，旧revision1/2拒绝和START为历史。文件是唯一交接依据。

> **S01 revision2主审结果：仍未放行S02。** 超时保活已通过，但oracle仍漏报Ready时间顺序、重复accepted copy_id、terminal-before-acceptance；RESULT/manifest还有合同缺项。下一步只执行[R3修正提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/R3-REPAIR-PROMPT.md)，文件是唯一交接依据；主审新ALLOW_S02决定之前禁止S02。

> **S01复审修正：** revision1有测试产物但主审发现超时提前释放及oracle漏检，PASS_CPU不成立；S02禁止开始。下一步只按[V2-S01 revision2详细工单](inference-p0-subplans-v2-20261022/S01-REVISION2-WORK-ORDER.md)修CPU模型。报告/原始事件/收据必须落盘，文件为唯一交接依据，主审独立文件ALLOW_S02才放行。下方“R1未实现/只有START”是修正前历史，不再代表现状。

本版已完整落盘，当前仅拆分文档，没有执行任何子方案。共32张：25主线、4可选F5、3按需补证/修复。

- [总调度与全部编号](inference-p0-subplans-v2-20261022/README.md)
- [公共门禁/验收/请求预算合同](inference-p0-subplans-v2-20261022/COMMON.md)
- [第一张V2-S01实施与逐项验收](inference-p0-subplans-v2-20261022/plans/S01.md)
- [第一张V2-S01可复制引导提示词](inference-p0-subplans-v2-20261022/prompts/S01.md)

每张卡都分别写了允许/禁止、前置收据、源码位置/接口、实施步骤、验收ID和硬条件、命令/待实现入口、失败回退、最终收据。执行一张就停，用户确认其通过再派下一张；不自动串行跑完整方案。

旧inference-p0-subplans-20261022.md及旧S00–S17原件保留，不覆盖；它们与V2编号不同。务必使用完整编号V2-S01。R0工具6+37项已过不等所有权/原生已过，当前从V2-S01开始。
