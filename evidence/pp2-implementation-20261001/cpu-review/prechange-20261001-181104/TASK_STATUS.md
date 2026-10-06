# 任务状态

> 2026-10-01 最新任务状态和 P1–P8 推进清单见 `CURRENT_STATE.md`。下表为早期批次历史，当前已经构建、验证真实 PLE、运行过失败的单组模型加载；PP2 与真实 MTP/API 尚未通过。

| 工作块 | 状态 | 证据/门槛 |
|---|---|---|
| 独立源码及分支 | 源码准备验收通过 | P0 source-manifest.json；8个核心文件与基线一致，Git对象无共享inode |
| 1.2方案副本及新通信约束 | 已保存 | 方案原始哈希保持一致；TASK_BOUNDARY.md |
| 独立构建/临时/缓存/日志路径 | 已建立空目录 | 尚无 CMakeCache 或编译产物 |
| fastllm6依赖 | 待安装 | 已查询环境缺少 ftllm、numpy、服务及模型工具依赖 |
| 只读资源检查 | 已加入并完成7项模拟逻辑验收 | tools/tp5_resource_check.py；test/basic/test_tp5_resource_check.py；不创建CUDA上下文 |
| 防爆加载基础层 | 独立SM75 CUDA库构建及CPU预算测试通过 | evidence/p2-20261001/p2-build-result.json；已接入ReadRawRange、4GiB闸门和MTP区间入口；真实模型RSS/加载仍未实测 |
| 本批主机资源快照 | CPU门禁等待 | GPU 0–4均无进程/显存/利用率；CPU约99.8%，结果保存在 preparation-checks.json |
| P1头分配/CPU行查表/stage映射 | 待实现 | 先写CPU/小算子测试 |
| SM75 MTP BF16及P2P实测 | 待实现及运行 | 按所需GPU集合等待门禁；禁止主机内存中转 |
| P2–P8 | 待实施 | 逐阶段证据与验收，不静默关闭MTP |
| 与SSD集成/master | 未执行 | 两个功能分别完成后集成验收，master另获批准 |

本批为用户指定的“独立源码准备先做”。记录了已准备内容，不代表工程和模型验收完成。
