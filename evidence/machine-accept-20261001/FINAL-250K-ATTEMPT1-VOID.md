# 250K 第一次尝试（2026-10-01 22:51–22:57）：**作废，未完成**

## 事实
- 命令与冻结库：`65d7791da88fd83e…`（与 P4 冻结一致），v4，单条 250000 token 请求。
- 产品侧实际表现：请求**成功返回**，`prompt_tokens=248943`（冷启动 `cached_tokens=0`），
  说明服务确实吃下了约 24.9 万 token 的上下文（模型上限实测 262144）。
- 失败点：**我方测试脚本自检过严**。脚本拿 `size=250000` 做 ±512 的容差比对，
  而分词器预算值是 248943（低 1057），于是抛
  `RuntimeError: 无效 usage=… expected≈248943`；随后 finally 停服，exit=-15。
- 结论：**这不是产品缺陷**，是验收脚本的判据 bug；本次按用户裁定作废，改为"随机分段真实流量"场景重跑一次。

## 保留的现场
- `evidence/machine-accept-20261001/final-250k-run.log`（完整 stdout/stderr）
- `build-rewrite/ssd-throughput-v4/final-250k-20261001/final-250k-r1/`（manifest.json、round-1/{cache,server.log,request-250000-0.json,command.json,loaded-library.txt}）

## 未做的
- 未做独立审计、未做重启命中、未等排空（异常直接中断）。
