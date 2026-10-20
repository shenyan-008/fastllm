> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

> 本旧提示词不再作为接手指令；请复制20261020的新提示词。

# 新窗口完整接续提示词（2026-10-18 11:00）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

唯一方案：[request-observability-contract-20261016.md](request-observability-contract-20261016.md)。**当前状态看 28 节**；下面代码块可完整复制给下一 AI。纯文本同份保存于 [NEXT-WINDOW-PROMPT-20261018b.txt](/mnt/nvme/LLM/0925/logs/ssd-handoff-20261018T1100Z/NEXT-WINDOW-PROMPT-20261018b.txt)。

~~~text
接手 /mnt/nvme/LLM/0925 的 FastLLM 请求观测与 B21 SSD→L1 性能任务。先读文件、核对 Git 与现场，再行动；不覆盖新提交或未提交改动。

源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
分支：fix/pstate-accesslog-silent-20261015
HEAD：1967522f（docs-only；代码 4c2ce5fa）；无代码改动，交接文档有未提交更新（git status 可查，勿 checkout/reset 丢弃）
库：ac98f7b3dd903c2de9a8d566c6f066b62e33626edd70f7840187166bbc7c73d4
回退点：checkpoint/pre-b21-t0-20261017T1144Z（2018651f）；checkpoint/b21-10k-20261017T2230Z（4c2ce5fa）。未 push。

【必读顺序】
1) docs/request-observability-contract-20261016.md 第 28 节（本窗口回退与真实命中）、25 节（未闭环 16 项）、27.7（10K 演进）、27.3（原部署命令）。
2) AGENT_HANDOFF.md 末节【2026-10-18 11:00 +08 B21 回退窗口交接】。
3) TASK_STATUS.md、docs/request-observability-handoff-20261016.md、本提示词。
4) /mnt/nvme/LLM/0925/EXPERIENCE.md 末尾 2026-10-18 的 8 条（违规与教训，必读）。
5) 流式看 logs/actions.jsonl 最近记录，不整份输出。

【当前现场：不要自动启停/部署】
2026-10-18 11:00 +08：8080 LISTEN，server pid 88386（旧库 ac98f7b3）；监控 pid 91713（2 s，run logs/user-deploy-monitor-20261018T1015Z，约 11:15 到期，到期只退监控、不停服务）；GPU0–4 已加载（14465/14355/14355/14355/4927 MiB）。
候选库 bfc5a01b 已按用户指令回退；5 个文件改动在 logs/t0-window-20261018/rollback-bfc5a01b.patch。
任何 restart/deploy 必须先拿到用户对该次动作的逐字指令；一次指令只做一次；不要用选项选择替代授权。

【已确认事实】
- 真实命中（旧库）：请求 …2999df08…，92534 token，L3→L1 90112；read 3767.888 ms（782.171 MiB/s）、import 4758.969（pre_pub 2824.366 + l1_pub 1920.651）、total 8528.494 ms、restore_tokens_s 10565.992、payload 3090294253 B；publish identities 176.951 / lease 206.305 / callback 401.966 / adopt 347.094 / commit 637.424（prepare 467.601、alloc 139.668）。
- 命中判定只看 token/media 前缀（Prefix(ctx,length)），不看 KV 内容链；检查点只能覆盖到自身长度；冷启动后第一条请求若库里没有同前缀检查点，整段重导属正常，不是缓存损坏。
- 候选库首条请求（91808 token）MISS 的取证：v9 检查点 128000+ 比它长；91776 是 10-16 另一段；A 与 v9 的 block 0/1 同、block 2 不同；A 写出的 90112 被旧库命中 ⇒ 候选写路径/身份键兼容。详见 28.3。
- 候选 T0：读取 478.2 → 203.4/217.0 ms（约 2.2x），hash_order_digest=3d4518b7…1989、哈希字节 358806249 与基线一致；hostlimit、direct-publish PASS。

【下一步（由用户决定）】
1. 是否重试候选 bfc5a01b：后台构建 → read-amp T0（摘要/哈希字节一致）+ hostlimit + direct-publish → 用户逐字下令部署一次 → 用“同前缀且长度 ≥ 检查点”的请求验证命中，不要用短于检查点的新请求判断。
2. 20K 预算：读取 5.37→2.5 s、pre_publication 3.84→2.0 s、L1 发布 2.91→1.5 s，总恢复 ≤6.40 s。
3. 其余未闭环项按 25 节；不因本次提速自动关闭。

【规则（违反过，必须遵守）】
- 不自动启停/部署；构建只用后台 job（run_in_background），前台不跑；同一 build 同时只允许一个 make。
- 每次动作先写 logs/actions.jsonl（命令、cwd、提交、构建、日志、GPU、环境、预期），成功/失败都追加真实退出码与原因。
- 启动前四项检查：ls /dev/nvidia*、nvidia-smi、8080 空闲、跨调用存活；缺一不可。
- 回退/丢弃未提交改动前：存补丁、列文件、向用户确认。
- 不 push/reset/clean；不改受保护 master/旧 build；不覆盖历史日志/SSD。
- 目录：build 只进 build、日志只进 logs、实机输入只从 测试、SSD 只进 SSD。
- user 是 debug/raw 严格子集；新增指标先 native/debug/raw 再 user；颜色不动；raw/server 无 ANSI。
- 禁止取消/弱化记录或对象摘要、改用格式不兼容的哈希、跳过命中、额外 forward/GPU 同步、长跑定位。
- 经验教训写 EXPERIENCE.md（ERR|/EXP| 单行），不另建独立文件；阶段结束本地中文 tag checkpoint，不 push。
- 汇报性能分“实测/估算”，附 raw 事件字段与文件路径；先证据后动作。
~~~

说明：本提示词对应 contract 28 节；若 28 节与旧章节冲突，以 28 节为准。
