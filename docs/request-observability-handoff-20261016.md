# 请求观测交接（2026-10-18 11:00）

唯一权威方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)，**当前接续看 28 节**（本窗口回退与真实命中），计数 25 节，历史批次 26 节，10K 演进 27.7 节。

当前状态：源码 `4c2ce5fa`（HEAD `1967522f` docs-only），无代码改动，本窗口交接文档有未提交更新；库 `ac98f7b3…c73d4`；服务 8080 pid 88386；监控 pid 91713（约 11:15 到期）。

B21：**10K 已达成**（最近真实 L3 命中 90112 token：10565.992 tokens/s、总恢复 8528.494 ms、read 3767.888 ms / 782.171 MiB/s）。**20K 未达成**，需总恢复 ≤6.40 s；预算 读取 5.37→2.5 / pre_publication 3.84→2.0 / 发布 2.91→1.5。

候选库 `bfc5a01b` 已按用户指令回退；5 个文件改动在 `logs/t0-window-20261018/rollback-bfc5a01b.patch`。回退原因与 MISS 取证见 28.3：lookup 只看 token/media 前缀；v9 检查点 128000+ 比首条请求 91808 长；91776 是另一段；候选库写出的 90112 被旧库命中，说明写路径兼容。

**不要自动启停/部署**；任何 restart/deploy 必须先拿到用户对该次动作的逐字指令。新窗口入口：[request-observability-next-window-prompt-20261018b.md](request-observability-next-window-prompt-20261018b.md)。经验教训：`/mnt/nvme/LLM/0925/EXPERIENCE.md` 末尾 2026-10-18 的 8 条。


## 2026-10-18 18:15 更新（本窗口交接）

- HEAD **989be2bc**（Revert 重叠实验），工作区干净；部署库 **ee86cd0c…1420**；服务 pid **77808**；监控 **81757**（run logs/user-deploy-monitor-20261018T1810Z）。
- 最近真实命中（102400 token）：read **3632.959 ms**（917.499 MiB/s）、import 5617.331、总恢复 **9252.266 ms**、**11067.559 tokens/s**。
- 分解：read = 盘 2.3 s + 哈希 1.2 s 串行（thread 累加 7.6 s / 11.6 s）；load_phase join 1632.7、loop 1662.1；h2d assemble 1876.6 + h2d 800.3；publish 2110.0（commit 710.9/prepare 526.4）。
- 本轮否决并回退：A/B 重叠（read→5118 ms，线程翻倍互抢）；scratch 复用（无收益，且 c7699331 于 14:48 触发 GPU0–4 掉驱动）；CanonicalKey 预计算（T0 仅 2.2%，未部署）。
- 保留：零初始化移除（kv -287 ms）、H2D/span/read/load_phase 计数。
- 硬件：E5-2696 v3 无 SHA-NI（36T，AVX2）；Digest 337 MB/s（1T）/2.86 GB/s（16T）/4.62 GB/s（32T）；SSD 2.9 GB/s（O_DIRECT）。
- 新窗口入口：docs/request-observability-next-window-prompt-20261018c.md；契约接续 29 节。
- 纪律：不自动启停/部署；任何 restart/deploy 需用户逐字指令；动作先写 logs/actions.jsonl；-j36+SM75；先 T0 后部署；没实测不报数字。

证据总包：docs/request-observability-b21-evidence-20261018.md。

新窗口提示词纯文本副本：logs/b21-handoff-20261018T1830Z/NEXT-WINDOW-PROMPT-20261018c.txt
