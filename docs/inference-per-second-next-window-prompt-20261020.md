> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

> **2026-10-20 首批修复已交付（未部署）：** [实现、验收与构建收据](inference-status-capacity-repair-20261020.md)。主实现 742a2fda，修正 777f0cb9；CPU/T0 范围通过（首轮夹具失败与定向复核均保留），新 build/inference-status-repair-20261020-r1 构建/165 文件/SM75/依赖/ABI 通过。库 SHA256 4d7a66bb…3dd75102。8080 最近无监听，本轮无启停/推理；真实 GPU/性能待用户实测。下面横幅为历史阶段。

# 新窗口接续提示词：推理每秒状态与有界重建（2026-10-20）

你接手 `/mnt/nvme/LLM/0925` 的 FastLLM。**先只读核对，不要自动改代码、构建、部署、重启、回退、清缓存或发 GPU/模型请求。** 上一 AI 已完成“推理每秒状态显示”和“v4 重建有界化”，本轮由你接续；具体动作等用户指定。

## 必须完整读取

1. `fastllm/docs/inference-per-second-handoff-20261020.md`（完整交接，唯一入口）。
2. `fastllm/docs/inference-per-second-20261020.md`（实现、证据、边界）。
3. `fastllm/AGENTS.md`、`LIMITS.md`、`AGENT_HANDOFF.md`、`TASK_STATUS.md`。
4. `/mnt/nvme/LLM/0925/EXPERIENCE.md` 末尾 2026-10-20 记录。

## 当前现场（须只读重核）

- 源码 `/mnt/nvme/LLM/0925/fastllm`，分支 `feat/inference-per-second-status-20261020`，代码 HEAD `5d002511`（文档提交后以 `git log -1` 为准），基于 master `5aeae878`（master 未改）。
- 工作区只有 57 项 `evidence/ple-ssd-20261001/` 历史删除，未暂存；不得恢复、删除或暂存。
- 构建 `build/inference-per-second-20261020T043919174159705Z`，库 SHA256 `3ce5aa795a963f8ce325f236dd981a21da91349e4751b3734c521396663a1599`。
- 8080 LISTEN，GPU0–4 已加载（最近观测 pid 1170079，以只读核对为准）；新缓存 `SSD/dev-20261020T054632Z`（约 516 MB）。
- 旧缓存 `SSD/20261019`（约 65 GB）用户已同意舍弃，**未删除**；不要为它做重建或清理。
- **缓存路径改指**：用户 2026-10-20 13:57 指定后续使用 `SSD/20261020`（已创建，空目录）；当前运行实例仍使用 `SSD/dev-20261020T054632Z`，重启时按 `SSD/20261020` 部署。
- 旧缓存服务侧 `v4_record_length` 与离线探针不一致的问题，用户已决定关闭，不再追。

## 已完成（有原始证据）

- 每秒打印：请求活跃期间每秒至少一行；空转也打印（`0 events`）；一秒内多条全部输出；带时间戳；带 RSS/可用内存/load1/GPU 利用率/显存。
- `server.log`/`raw.log` 始终 debug 全量；终端与 `user.log` 是 user 投影，user 只复制原始字段。
- 有界重建：`ControlLogReader` 逐条 pread + 增量 SHA-256；合成 2.1 GiB 峰值 RSS 4470→377 MB；生产日志 9,694 条扫描 379 MB。
- 元数据上限写入/读取已对齐，离线可解码 9,694/9,694 条。
- CPU 42+8+5 项通过（1 skip：原生探针未提供）；真实 raw 回放 208/208。
- 新空缓存实机：text_long 3.72 s、cached 5248；`测试/3.png` 输出正确。

## 未闭环

1. **多次请求后 SSD/L1/L2 缓存突然失效**：未定位、未修复。线索：`no_published_checkpoint` 出现时
   catalog 已有 checkpoint；无 `invalidat*`/`evict*` 记录。需要 T1 受控复现（同前缀连发 N 次，
   逐次记录 lookup/publish/promote），不要直接上长跑。
2. **缓存剩余容量显示**：SSD 用 `CapacityStatus()`（现成）；L1 用 `maxPages`/`FreePageCount()`；
   L2 容量有 `Qwen35L2HostKVPoolLimitBytes()`，已用 `Qwen35SpillStats.poolBytes` 受
   `FASTLLM_PREFIX_CACHE_SPILL_STATS` 开关控制。等用户定 L2 走开关还是补 getter，再实现。
3. 117K/256K 长上下文性能与 B21 目标未验收。
4. 旧缓存目录 65 GB 是否删除未定。
5. 服务侧与离线探针的 `v4_record_length` 差异（用户已关闭，仅备查）。

## 纪律

- 每次行动先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl` 并 fsync；阶段结束立即更新 `EXPERIENCE.md`、本交接、`AGENT_HANDOFF.md`、`TASK_STATUS.md`，**不等用户提醒**。
- 能后台运行的必须后台，不占用用户会话；长任务用后台作业并写日志。
- 构建只进 `build`，`-j30` + 显式 `-DCMAKE_CUDA_ARCHITECTURES=75`；日志只进 `logs`；实机输入只从 `测试`；缓存只在 `SSD`。
- 不改 master、不 push/reset/clean；GPU 启动与真实推理默认由用户发起，不据旧授权自动启停。
- 有需要用户拍板的，停下来问；反复失败或无进度必须汇报，不继续可预见失败的路径。

## 第一步

只读核对上面的分支、HEAD、库 SHA、服务/端口、缓存目录；有差异先报告。然后等用户指定方向。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
