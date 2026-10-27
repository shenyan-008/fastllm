# V2-S01 revision2唯一修正工单入口

当前S01主审未通过，S02禁止开始。只修CPU模型，不实施native。

- [详细工单](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/S01-R2-WORK-ORDER.md)
- [固定汇报与文件交接合同](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/REPORT-CONTRACT.md)
- [直接复制的引导提示词](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/HANDOFF-PROMPT.md)
- [主审机器决定](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/REVIEW-DECISION.json)
- [必需case清单](../../../logs/p0-s01-review-handoff-20261022T052218Z-03ce22de/REQUIRED-CASES.json)

文件是唯一交接依据。原子AI可继续原会话或新会话，但都必须读文件、创建新RUN、只做本工单、提交HANDOFF-INDEX路径SHA，不能凭聊天或旧PASS_CPU进入S02。
