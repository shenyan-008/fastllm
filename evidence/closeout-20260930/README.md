# 2026-09-30收口交接入口

阅读顺序：

1. CURRENT_STATE.md：与根AGENT_HANDOFF.md、evidence/docs/AGENT_HANDOFF.md逐字一致的当前交接。
2. IMPLEMENTATION_PLAN.md：实施顺序、门禁与待用户决策。
3. HANDOFF_PROMPT.md：复制到新窗口后要求AI先读完整交接资料。
4. RUNBOOK.md：具体核对、构建、CPU、注入、GPU和回退入口。
5. PERFORMANCE_CORRECTION.md与current4096-summary-correction.json：更正449 MB/s的完成时间分母。
6. ACCEPTANCE_CHECKLIST.md：已通过、未完成和条件验收。
7. CURRENT_MANIFEST.json：当前源码、库、配置、二进制、原始证据指纹。
8. DOCUMENT_BACKUP.json、DOCUMENT_VALIDATION.json：备份与文档验收。

原始日志不覆盖：build-closeout-final.log、closeout-test.log、store-test.log、hostlimit-test.log、cache-test.log、red-closeout.log、current4096-summary.json、prestate.json。旧汇总必须与更正文件一起读，不能单独当成门禁通过。

docs-backup-20260930中的.before文件是历史备份；其旧结论不代表当前状态。文档落盘不代表产品P6完成，也不代表Git提交、线上部署或后续执行授权。
