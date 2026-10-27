> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 本旧提示词不再作为接手指令；请复制20261020的新提示词。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 新窗口完整接续提示词（2026-10-18）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

唯一方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)。当前状态看 27.7 节；下面代码块可完整复制给下一 AI。纯文本同份保存在 [NEXT-WINDOW-PROMPT-20261018.txt](/mnt/nvme/LLM/0925/logs/ssd-handoff-20261018T0848Z/NEXT-WINDOW-PROMPT-20261018.txt)。

~~~text
接手 /mnt/nvme/LLM/0925 的 FastLLM 请求观测与 B21 SSD→L1 性能任务，继续当前分支与现有证据，不覆盖新提交或未提交改动。先读文件并核对 Git，再行动。

源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
分支：fix/pstate-accesslog-silent-20261015
HEAD：4c2ce5fa（工作区干净）
回退点：checkpoint/pre-b21-t0-20261017T1144Z（2018651f，本轮优化前）；checkpoint/b21-10k-20261017T2230Z（4c2ce5fa，10K 版本）。未 push。

【唯一权威方案】
docs/request-observability-contract-20261016.md：当前状态看 27.7 节，未闭环计数看 25 节，历史批次看 26 节，原配置完整命令看 27.3 节；27.4 的“下一步”已被 27.7 取代。
再读 AGENTS.md（工作区与源码）、AGENT_HANDOFF.md、TASK_STATUS.md、docs/request-observability-handoff-20261016.md、docs/request-observability-next-window-prompt-20261018.md。
流式查看 logs/actions.jsonl 最近记录，不整份输出。
每次行动（读取、命令、修改）先实时写 actions.jsonl；记录失败即停止。

【当前成果：10K 已达成，20K 未达成】
- 128000-token 用户实测：restore_tokens_s=10545.411、总恢复 12137.981 ms、read_ms=5369.602、import_ms=6766.121、read_mib_s=770.567、verified_payload_bytes=4338626455。
- 发布 2905.334 ms：identities 274.3、lease 365.7、callback 618.9、adopt 527.8、commit 895.5（prepare 660.1 / alloc 192.5 / mutate 9.4 / trim 0.07 / wait 0）、host 6.5、diag 0；key_avg_len=1238 B。
- 分段：读取 5.37 s / pre_publication 3.84 s / L1 发布 2.91 s。
- 速度演进：4269.352 → 7212.412 → 7372.748 → 7901.542 → 8750.835 → 8999.362 → 9039.327 → 10545.411。
- 原始请求（117760 token，4269.352）仅作基线；各请求长度/内容不同，不是严格配对性能测试。
- 20K 需要总恢复 ≤6.40 s（128000 token）；当前 12.14 s。

【当前现场：不得自动启停】
2026-10-18 08:48 +08 快照：8080 无监听、server/colorizer 已退出、GPU0–9 显存 0、监控 324148 已退出；原服务 320245 在 22:36 后不再存在，原因未采集。新窗口不得自动重启服务、不重发长请求；部署/重启必须由用户明确要求后执行（原命令见 27.3 与 logs/user-deploy-monitor-20261017T102123Z/complete-direct-user-command.txt）。当前构建库 SHA256 ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4。
构建：固定 build /mnt/nvme/LLM/0925/build/request-observability-20261016；服务运行时重建必须先 cp/mv 旧库再链接；SM75、make -j30、error_count=0。

【下一步（按收益排序）】
1. 读取 5.37 s → 2.5 s：读取/校验/H2D 阶段解耦（队列）+ 32 线程；已实测 32 线程聚合 SHA-256 3.32 GB/s，9.2 GB 校验地板约 2.8 s，当前只跑出约 1.4 GB/s。
2. pre_publication 3.84 s → 2.0 s：先补 cache_h2d_profile（copy/sync 分段，不增加同步），再分批异步与拼装/发布重叠。
3. 发布 2.91 s → 1.5 s：commit prepare 0.66（key 仍 1238 B，可继续压 family/layout）、alloc 0.19、adopt 0.53、callback 0.62。
每步先用 T0/CPU 提前复现，必要时压缩 T1，禁止长跑定位；改动前自审，改后跑 direct-publish T0、test_disk_prefix_hostlimit、read-amp T0；一次只部署一个批次并让用户实测。

【证据】
logs/ssd-read-amp-t0-20261017T1145Z（T0 报告、strace、线程 sweep、ledger/publish T0）；
logs/user-deploy-monitor-20261017T2035Z 至 2205Z（逐次部署边界、resource-samples、ready 收据、publish-t0）；
logs/debug-user-deploy-20261016-r8.raw.log/.server.log（原始时间线，最后写入 2026-10-17 22:36:33）。

【不可丢失的规则】
user 是 debug/raw 严格子集；新增指标先 native/debug/raw 再 user；颜色不动；raw/server 无 ANSI。
禁止取消/弱化记录或对象摘要、改用格式不兼容的哈希、跳过命中、额外 forward/GPU 同步、长跑定位。
不要自行设定或降低性能阈值；20K 若实测不可达，先给上限与证据，由用户决定是否改校验/格式。
禁止 push/reset/clean、改受保护 master/旧 build、覆盖历史日志/SSD。
目录：build 只进 build，日志只进 logs，实机输入只从 测试 取，SSD 只进 SSD。
阶段结束保存中文本地 Git checkpoint（tag），不 push。
~~~
