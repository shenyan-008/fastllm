# 任务状态（2026-10-05最终）

- [x] 部署速度优化：ready235884→119758ms；本轮最快合格成品采用。
- [x] 权重合并规则完整名索引：真实75047名0差异，原规则/校验顺序保留。
- [x] 竞技场块288MiB：真实d_malloc2880/d_free480，预算峰值不变。
- [x] Qwen4 TP加载并发结构修复：先预建节点，输入即释放，join后erase。
- [x] 每轮测速/历史/库SHA/输入输出/资源采样落盘；慢版不采用且保留证据。
- [x] 最新库SM75/j36编译成功及实际进程maps验证；最终三请求真实API通过。
- [x] 最新源码/库/diff快照与重放/回退交接。
- [ ] TSan运行（本机unexpected memory mapping，未声称通过）；网页UI/远程CI/全量prompt验收未执行。
- 未在本轮执行：commit/push/master合并，MTP k2/4/8、跨请求流水线、SSD集成。

权威入口：evidence/pp2-load-speedup-20261005/FINAL-RESULT.md；完整验收final-stable288-20261005-r1/report.json；选择best-version.json；历史speed-history.jsonl。CURRENT_STATE.md记录当前实际库SHA。
