# 任务状态：27B部署提速（2026-10-05）

- [x] 用户要求原成果先本地提交，仍在feat/qwen38-tp5-pp2-mtp分支。
- [x] 27B参考配置基线74036ms，同组74015ms；源/实际库/门禁核对。
- [x] FP8按设备重排锁68703ms（e3b92d0c）。
- [x] 同层peer复用70056ms拒绝并精确回退。
- [x] 下一层raw读取离线范围/字节/吞吐/预算验证，单线程74020ms拒绝并精确回退。
- [x] 同窗口4线程读取/上传重叠，两轮66202/65106ms，采用当前最快65106ms（43bc2492）。
- [x] CPU契约与ASan/UBSan、SM75/j36构建，实际进程maps/SHA验证。
- [x] 两轮各四固定请求+8并发短请求（bd18486b），所有字节/usage/finish与基线一致；DFlash/prefix可用。
- [x] 每轮速度/失败决策/来源/资源/输入输出落盘；快照、回退、交接及当前索引更新。
- [ ] 未执行长期稳定/混合长并发/全量图像与tool-call/全logits/TSan/网页UI/远程CI，不声称通过。

当前入口：evidence/qwen38-27b-load-speedup-20261005/FINAL-RESULT.md；best-version.json=raw-layer-overlap-r3；源/库快照best-raw-layer-overlap4/。本轮服务已自动退出，仅停本轮进程；未推送或改写Git历史。

历史Qwen4：235884→119758ms及map节点稳定修复已提交da5c8955/62050e70，详证evidence/pp2-load-speedup-20261005/FINAL-RESULT.md。MTP k2/4/8、跨请求流水线与SSD集成未在该任务完成。
