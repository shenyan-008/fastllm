# 当前请求观测状态（2026-10-18 18:15）

唯一方案：docs/request-observability-contract-20261016.md，当前接续看 29 节（读/发布实测、已回退实验、下一步），28 节上一窗口回退，25 节计数，26 节历史批次，27.7 节 10K 演进。新窗口提示词：docs/request-observability-next-window-prompt-20261018c.md。

| 工作项 | 当前状态 |
| --- | --- |
| 分支/提交 | fix/pstate-accesslog-silent-20261015，HEAD 989be2bc（Revert 重叠实验），工作区干净 |
| 部署库 | ee86cd0c2f412052f1bf13438bf2be0fa3e605960d7d91b24c4cbc7e55351420 |
| 服务/监控 | pid 77808，8080 LISTEN；监控 pid 81757（run logs/user-deploy-monitor-20261018T1810Z） |
| B21 最近真实命中 | 102400 token：read 3632.959 ms（917.499 MiB/s）、import 5617.331、总恢复 9252.266 ms、11067.559 tokens/s |
| B21 20K | 未达成；100k 口径需总恢复 ≤5.0 s，当前约 9.25 s |
| 已回退/否决 | A/B 重叠（read 3.6→5.1 s）、scratch 复用（无收益且 14:48 GPU 掉驱动）、CanonicalKey 预计算（T0 仅 2.2%，未部署） |
| 保留改动 | 零初始化移除（kv -287 ms）、H2D/span 计数、read/load_phase 计时 |
| 下一步候选 | 有界 8+8 读流水；发布分片并行提交（T0 可验）；assemble 真实字节计数（12.8 GB 推断未证实） |
| 纪律 | 不自动启停/部署；动作先写 logs/actions.jsonl；-j36+SM75；没实测不报数字 |

最后核对：lib sha256 = ee86cd0c…1420，/proc/77808/maps inode 与磁盘一致，8080 LISTEN。

证据总包：docs/request-observability-b21-evidence-20261018.md（现场/实测序列/逐段事件/实验台账/掉卡事故/硬件/未证实项）。
