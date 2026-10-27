> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

> **2026-10-20 用户授权已实际部署：** [新版本部署与监控](debug-evidence-deployment-20261020.md)。23:48:55 ready，8080/server284807/colorizer284806，实际新production库d28cc597…94e7d、native5a4b2d04/Pythonb8e46241已核对。中文user与完整debug日志新目录user-deploy-debugrepair-20261020T154610621587450Z-284801；独立5秒/2小时监控。只启动一次，未停止旧服务（启动前已无服务），未发推理请求，断连实机验收待用户；master未改。下方历史“未部署”状态已过时。

> **2026-10-20 最新交付：** [断连事实源与终态修复](debug-evidence-repair-20261020.md)。新build/debug-evidence-repair-20261020-r1/production已成功，SM75/-j36，库SHA d28cc597…94e7d；native5a4b2d04/Pythonb8e46241。联合失败已定向关闭、独立复核29项及新库依赖2项全过，en/zh/raw无损。中文/英文部署脚本在logs/debug-evidence-repair-20261020-r1/deployment，未执行，由用户切换实测。当前旧服务未动、master仍5aeae878，57项历史删除未暂存；真实GPU/客户端超时/插件源码归责未验收。下面均为历史阶段。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

> **2026-10-20 首批修复已交付（未部署）：** [实现、验收与构建收据](inference-status-capacity-repair-20261020.md)。主实现 742a2fda，修正 777f0cb9；CPU/T0 范围通过（首轮夹具失败与定向复核均保留），新 build/inference-status-repair-20261020-r1 构建/165 文件/SM75/依赖/ABI 通过。库 SHA256 4d7a66bb…3dd75102。8080 最近无监听，本轮无启停/推理；真实 GPU/性能待用户实测。下面横幅为历史阶段。

> **2026-10-20 首批修复接续：** [推理状态与容量修复](inference-status-capacity-repair-20261020.md)。代码 742a2fda，CPU/T0 67 项已有通过证据（首轮两项夹具失败、定向复核通过）；新目录后台构建中，未部署；旧现场以下保留历史。

# 推理每秒状态显示与 v4 有界重建（2026-10-20）

本文记录 2026-10-20 下午在 `feat/inference-per-second-status-20261020` 上的实现、验收证据、部署方式与未闭环项。所有数字均来自当轮原始日志，路径见文末。

## 1. 用户要求

1. 推理请求期间每秒都要打印；**空转也必须打印**，除非请求结束。
2. 一秒内发生多条输出时必须**全部打印**，不得拦截、截断、合并。
3. 每行必须有**时间戳**；并带 CPU/内存/GPU 监控值，避免另开后台监控。
4. `user` 是给用户看的视图，`debug` 是给 AI/开发看的完整事实；
   **后端日志始终保持 debug，不受 user 影响**；user 必须是 debug 的严格子集。
5. 终端显示 user；无终端时 user 视图也要落盘。
6. 必须新建分支，不得复用 `fix/request-phase-heartbeat-20261020`。

## 2. 分支与提交

- 分支：`feat/inference-per-second-status-20261020`，从 `5aeae878`（master）新建。
- 相对 master 只改 3 个 Python/测试文件 + 2 个 C++/头文件，C++ 其余部分零改动。

| 提交 | 内容 |
| --- | --- |
| `22a95e4a` | 每秒状态显示（native/python 分源、不合并） |
| `87e71268` | 时间戳 + 进程 RSS/主机可用内存/load1/GPU 利用率/显存采样 |
| `51099ee3` | `--user-log` 用户视图独立落盘 |
| `8c0777a8` | v4 重建改为有界流式扫描（`ControlLogReader`） |
| `402fd3fa` | 元数据值上限写入/读取对齐 |

## 3. 实现

### 3.1 每秒显示
- `tools/fastllm_pytools/terminal_colorizer.py`
  - `_USER_EVENT_FIELDS` 增加 `("progress","progress")`，只挑选原始字段。
  - user 行区分来源：`Native <phase>` 与 `Callback`，两者数值不混算。
  - 行首保留原始时间戳：logger 前缀（本地时间）或事件里的 `timestamp_utc`。
  - 新增 `--user-log`：把 user 视图单独写文件；`server.log`/`raw.log` 始终是全量 debug。
- `tools/fastllm_pytools/request_progress.py`
  - `RequestProgressReporter.start/stop/_pump_loop`：请求活跃期间每秒 `maybe()` 一次，
    即使没有回调也输出一行（`callback_events=0`），用于排查“GPU 空转几十分钟”。
  - `_ResourceSampler`：进程级单例，每秒采 `/proc/self/statm`、`/proc/meminfo`、
    `/proc/loadavg`、`nvidia-smi`（无 pynvml），所有并发请求共用一份快照。
  - `maybe()` 与计数自增加锁，避免 pump 与回调线程互相覆盖。

### 3.2 v4 有界重建
- 新增 `prefix_v4::ControlLogReader`（`disk_prefix_format_v4.{h,cpp}`）：
  128 字节头 + 分块 payload 的 `pread`，增量 SHA-256（EVP），对象批次仍只覆盖对象表前缀。
- `RebuildIndexBareLocked` 不再 `ReadWholeFile`，改为逐条扫描 + 按条读 payload。
- 分类语义（Complete / UncommittedTail / CorruptControl）、序号严格递增、
  torn-tail 截断、原子 rename 全部保持不变。
- 单条 payload 上限 `kMaxPackedPayloadBytes = 16 MiB`，因此重建内存与日志大小无关。

### 3.3 元数据上限
- 原实现写入侧只受 16 MiB 记录上限约束，读取侧却限制 1 MiB，导致写入的记录读不回来。
- 现将 `kMaxMetadataValueBytes` 统一到记录载荷上界，并在三处写入点加同上限校验。

## 4. 验收证据

| 项目 | 结果 |
| --- | --- |
| CPU 用例 | 42（projection）+ 8（colorizer）+ 5（progress）全部通过，1 skip（原生探针未提供） |
| 真实 raw 流回放 | 208 条 progress 事件 → 208 条 user 行，source 顺序完全一致 |
| 空转 | 图片编码 3.4 s 内 GPU 4–5%、每秒 `0 events` 仍连续打印 |
| 生产日志扫描 | 9,694 条记录，峰值 RSS 379 MB |
| 合成 2.1 GiB 日志 | 旧实现峰值 4,470 MB，新实现 377 MB；记录数/摘要一致 |
| 撕裂尾/全零尾/坏摘要 | 新旧实现分类与记录完全一致 |

## 5. 部署

- 库：`build/inference-per-second-20261020T043919174159705Z/tools/ftllm/libfastllm_tools.so`
- 后端 `FASTLLM_OBSERVABILITY_MODE=debug`，colorizer `--mode user --user-log ...`。
- 全新空缓存目录启动，不依赖旧缓存。

## 6. 未闭环

1. **服务侧与服务外解码结果不一致 —— 已由用户决定关闭**：离线探针用同一库可解码全部
   9,694 条记录，但服务启动重建仍报 `v4_record_length`。用户已明确“旧缓存已同意舍弃，
   不再阻塞”，因此不再追这条差异；诊断上下文（offset/type/seq）保留在代码里备用。
2. 旧 `SSD/20261019`（68,973,019,136 B）经用户同意可舍弃，目前原样留在磁盘上，未删除。
3. 117K/256K 长上下文性能未验收；B21 目标未关闭。

## 7. 边界

- 本文不构成旧缓存可安全重建的证明，也不证明所有分支功能已合并到 master。
- 资源采样使用 `nvidia-smi` 子进程（环境无 pynvml），每秒一次、单例共享。

## 8. 2026-10-20 13:48 全新缓存实机验证

- 环境：全新空缓存 `SSD/dev-20261020T054632Z`，服务 pid 1162544，8080 ready，RSS 6.5 GB。
- `测试/.../text_long.json`：3.72 s，prompt 5366、output 128、cached 5248。
- `测试/3.png`：prompt 1551、output 20，输出“一位金发短发的女性身着黑色西装外套和白色衬衫，手持文件夹，站在书架前。”
- 终端每秒行：`Callback | 1.000s | 0 events | ... | rss 6969 MiB | host avail 52383 MiB | load1 4.91 | gpu 100 %`，带时间戳；`user.log` 已生成（56,953 B）。


## 2026-10-21 最终部署收据（当前）

用户最后明确要求立刻部署等待自己复现。00:16:24UTC对旧8958正常SIGINT，约1.7秒退出，无TERM；端口清空后00:16:25.991UTC一次启动r2。新API71839、中文user进程71840，8080 ready；实际maps路径/inode/SHA、manifest、101Python、CUDA_VISIBLE_DEVICES/PSTATE0–4、8080 metrics、NUMA/FT_THREADS未设置、SSD/20261020与原生产参数均核对。没有8192测试上下文限制，未清缓存。

库SHA256：4b8d8aa73338e6252e0453b702d62cd3779fb28f44d4a78560b1ff52ebccf7a0；native提交9bb1d7dcc22f7bea58c3a1cab46fb01b23290858，Python61b70c2d77fca6be163d1b4a046a24ca0ede3031。r2是独立完整包，原生库来自本轮fresh SM75/-j36构建，纯Python显示修正后复用同一库，不伪称二次全编译。原r1/所有失败记录保留。

新生产日志：/mnt/nvme/LLM/0925/logs/user-deploy-stalldiag-20261021T001624289280363Z。server.log/raw.log完整原始debug，user.log中文投影，diagnostics/request-*.json与events.jsonl为独立fsync现场证据，报障需整目录保留。FASTLLM_DIAGNOSTIC_STALL_SECONDS=15，sink真实进程env已核对。生产模型请求代发0，等待用户复现。后台monitor74364每5秒采样30分钟，UTC00:18:12起至00:48:12左右，届时只退出监控，服务debug与请求诊断继续。

完整ready收据：本run/READY-RECEIPT.json、ROOT-READY-REVIEW.json，以及阶段PRODUCTION-READY-r2.json。monitor/LAUNCH-RECEIPT.json与原始资源/事件采样。

验收分层：联合CPU/T0为140项0失败0错误1源码缺库skip；新包两原测试2/2关闭该skip。真实GPU5–9一次两请求完成/取消且抓3份诊断，原粗门禁因native有限收尾progress为false，原结果不改写。发现并修user取消后3条活动复活，最初61项3失败1skip保留，身份hook尾空白解析已修，4项定向0失败0错误0skip（含真实full raw和实际native probe）。最终r2真实CLI en/zh/debug与独立ABI exit0，raw/server字节一致，终态后user活动0，实机新增GPU请求0。

限制：历史长卡顿根因未证实；3快照来自正常请求，入口栈不是当前native用户态栈，kernel_stack读权限错误、128线程/字节和配额边界均真实记录。不能宣称所有死锁已修、无内存泄漏，或以后永不需要复现。每次新修复仍需遵守受控T0/T1。


## 2026-10-21 09:10 最终修复版已部署，等待用户真实复现

本轮最小原生修改为include/utils/prefix_cache_page_ledger.h：ObserveL1由每页全表扫改为最多64候选增量扫描，用canonical key书签，不留失效iterator、不调大软上限、不删活/durable/lease/quarantine记录；显式清理保持完整结果且改单pass。代码提交3ae254c1683aa3ba066c8f0683243f099224fd10。新/旧5target CPU语义及观察对照通过，但old-O2/new-O3不同，时间比仅观测对照、不能称严格A/B收益。三个失败因新fixture/编译适配已精确关闭，原始记录全留，不是多次GPU盲重试。

新库已在独立build/debug-evidence-stall-ledger-repair-20261021-r1/production成功配置/编译（SM75、make-j36、error0），复用不可变旧构建未改对象并实际重编2个header consumer，再链接新库。SHA256 d1a88100c1fab269d3677452c11f44522cb1e0b5c4797f1d6934c1ec40fb489a；依赖、5ABI、.debug_line及101Python/source manifest通过。源和master无合并。

生产实际切换：旧71839在01:08:20.326UTC仅一次SIGINT，01:08:20.954UTC正常退出/端口空，约0.628秒，无TERM/KILL。旧卡死proc/native线程/内存/maps/环境/diagnostics清单保存在新run/OLD-HANG-SCENE.json，旧全部raw和诊断未删。perf样本未收到则仍未收到，不包装成已定位当前PC。新实例01:08:20.958UTC单次启动，API139495/中文user139496/launcher139493；8080 ready。actual mapped.so新inode131743932/SHA、全101Python、manifest提交3ae254c1、CVD0–4/TP0–3/draft4/PSTATE0–4/8080 metrics/诊断sink15s/NUMA与FT_THREADS未设置均核对。

保留生产SSD/20261020、quota256GiB/L2 16GiB/checkpoint interval256及全部原生产参数，没有8192测试覆盖，没有清缓存。新日志根：/mnt/nvme/LLM/0925/logs/user-deploy-stallledger-20261021T010819740837480Z，server.log/raw.log完整原始debug，user.log中文投影，diagnostics为独立fsync快照。r2监控规则11CPUfixture通过，原样复用到新run/monitor-r2，PID140878，每5秒/30分钟，01:09:15.609UTC启动至约01:39:15.609UTC（09:39本地）只退出监控，服务诊断仍继续。

验收边界：本轮新库模型请求代发0，用户现在可开始实际复现。CPU已明确修了账本过阈值扫描悬崖，当前生产复发/性能闭环尚待用户；不宣称所有卡死和GPU利用率问题已根治。当前入口栈/128线程/权限/配额限制原样，实时告警按可信来源区分不确定阶段，不替代故障根因。

原始收据：本phase joint-cpu-r1-verified/RESULT.json及COMPARISON-SCOPE.json，build-artifact/ARTIFACT-RESULT.json，PRODUCTION-READY.json；生产run/READY-RECEIPT.json与ROOT-READY-REVIEW.json，monitor-r2/ACTIVATION-RECEIPT.json。阶段Git仅当前feature分支本地保存，不push/reset/clean/master合并，57项历史删除继续未暂存。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
