# V2-S01 revision3：只修oracle时序与收据，禁止S02

主审revision2仍未放行。超时保活修复已验证，oracle尚有三个直接反例漏检。

- [完整修正提示词](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/R3-REPAIR-PROMPT.md)
- [主审决定](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/REVIEW-DECISION-R2.json)
- [主审报告](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/REVIEW-REPORT-R2.md)
- [31case和9negative具体要求](/mnt/nvme/LLM/0925/logs/p0-s01-r2-main-review-20261022T054347Z-f056eee7/REQUIRED-CASES-R3.json)

文件为唯一交接依据。旧R1/R2文件不覆盖；新RUN/revision3仅CPU模型/oracle/acceptance/收据/报告修正，不改fastllm源码、不构建、不启停、不发请求、不运行CUDA/GPU、不进S02。新候选结果仍须独立主审绑定RESULT/ACCEPTANCE/source SHA的ALLOW_S02文件。
