# TP5 × PP2：当前状态（2026-10-05最终）

本轮模型部署加载提速已完成。当前最快合格成品ready **119758ms**，旧交接235884ms，减少49.23%；最初414020ms，减少71.07%。

库：`build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so`，SHA256 `8372adbda666a282f8d6c7ea2afc35322aad38c3771104d7beac99810f5524c1`。源码分支feat/qwen38-tp5-pp2-mtp，HEAD d39c5fab，工作区有本轮与此前未提交改动；实际API进程maps已验证使用这份库。

采用完整名合并规则索引、288MiB按层竞技场、Qwen4流式加载权重表节点稳定修复。蛇1560字符与旧参考逐字节一致/17-529-512；short391；prompt.txt严格GBK的8000token输入与reference逐字节一致/8000-8012-12；预算peak1481068544B不变、Swap0、CUDA0，测试服务已退出。

最终报告与重放/回退入口：`evidence/pp2-load-speedup-20261005/FINAL-RESULT.md`。速度历史只追加到同目录speed-history.jsonl；best-version.json指定采用版；best-final-stable288保存最新完整快照。

TSan运行环境不可用，GPU/RSS采样2秒存在短峰值局限，三请求不代表全量所有场景。MTP k=1与8K历史验收仍成立；k=2/4/8、真正跨请求流水线、统一全链预算和SSD集成未在本轮完成。没有commit/push/master合并或模型/他人进程改动。

旧文档历史已保留`evidence/pp2-load-speedup-20261005/documents-before-final/`及baseline快照，旧加载/I/O口径不能作为当前事实；load_other是混合残差，不用于墙钟收益。
