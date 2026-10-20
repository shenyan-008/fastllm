# Master 基准完成与最终交接（2026-10-20）

本次真实记录时间以 logs 中的 DOCS-UPDATE-RECEIPT.json 为准。用户已要求更换 AI，只授权更新全部相关文档、交接与新窗口提示词；本代理不继续实现、构建、部署或故障调查。此前已启动的唯一正式基准构建已完成，后台 worker 已退出。本文补充并覆盖旧交接中的基准选择、构建进度和当前入口，旧原始证据不改写。

## 1. 接手时先知道的结论

- **Master 新目录基准已完成 CPU、构建和静态产物检查**，结束于 2026-10-20T03:43:24.355301+00:00（台北时间 11:43:24），不是仍在构建。
- **没有进行模型部署、GPU 实测或推理请求，不能保证当前缓存上的启动成功。** 收据 deployment_verified=false、model_startups=0、gpu_requests=0。
- 唯一源码仍是 /mnt/nvme/LLM/0925/fastllm。已恢复 fix/request-phase-heartbeat-20261020；文档更新前 HEAD 为 79be40b7a84182ffd791e561066efd3b354d778c，之后仅本次交接文档提交。运行时代码检查点仍为 03a74c9a929e5d1a1b5de1725a16cfde8db00492。
- 受保护 master 仍为 5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d；没有修改、提交到 master 或合并修复分支。两次基准 worker 都曾临时 detached 检出固定 master，随后自动恢复原修复分支，前后 57 项删除状态逐字一致、暂存区为空。
- **57 项 evidence/ple-ssd-20261001/ 跟踪删除仍存在。** Git 对象完整、产品源码与旧基线相同，不等于整个项目历史没有损失。
- 用户已明确选择核查 master 并在 build 新目录建立基准，这一 CPU/构建任务已完成。**用户还没有要求下一 AI 自动启动该基准、回退运行库或修复存储。** 不再把“尚未决定是否建立 master 基准”当成当前状态；实际模型基准仍待用户操作。

## 2. 当前各版本与提交内容

| 对象 | 版本与实际含义 |
| --- | --- |
| master HEAD | 5aeae878，2026-10-20 07:37:57 +08；只改 AGENTS/AGENT_HANDOFF/EXPERIENCE/TASK_STATUS 四份文档 |
| master 上一次提交 | b6afe3cf，2026-10-20 07:19:18 +08；只改三份事故/重建交接文档 |
| master 最近产品代码 | 3add7de1d3fe58b50f4371995a44425831601940，2026-10-19 23:48:54 +08；P-State 默认 5/5/5 秒、5% 及 SSD 只用用户显式目录，并有对应测试 |
| 已接受 B21 合入源 | 9207bc9c；经 d63023ef 合入 master；后续产品差异为已记录的 SSD/checkpoint/jobs 与 P-State/显式目录默认值 |
| 当前修复分支产品代码 | 03a74c9a；只纠正自动部署心跳联动，请求每秒 phase_status 保留；master 未包含 0c97b019/1123e040/03a74c9a 这些请求/启动观测改动 |
| 文档更新前修复 HEAD | 79be40b7，仅交接文档；上一提交 978d3858 也仅文档 |
| 本次文档提交 | 查看 git log 和 logs/master-baseline-20261020T033751530535Z/DOCS-COMMIT-RECEIPT.json；不要把文档 HEAD 当新产品代码 |

只读核对证据：
- logs/readonly-takeover-20261020T032116-1792466476872624548.stdout.log：分支、全部 57 删除、03a..HEAD 仅文档、运行库 SHA、真实 SSD stat、与 master 两个存储文件空 diff。
- logs/readonly-takeover-20261020T032335-1792466615608398169.stdout.log：master ancestry/reflog、旧库 SHA、历史启动收据。
- logs/readonly-takeover-20261020T032444-1792466684653721298.stdout.log 及对应 actions.jsonl 完成记录：git fsck --full --no-reflogs --no-dangling 退出 0，无错误输出。
- logs/readonly-takeover-20261020T032649-1792466809701897607.stdout.log：六个提交的原始 git show --stat。
- logs/readonly-takeover-20261020T034935-1792468175430173453.stdout.log：三份库最新实读 SHA、SSD 元数据、8080 无监听。
初次沙箱内进程/ss 观测无宿主证明且 netlink 被拒，后来已在宿主可见环境只读重核；不能拿第一次空输出证明服务退出。

## 3. 三份库必须分开使用

| 用途 | 构建目录（均在 /mnt/nvme/LLM/0925/build） | tools/ftllm/libfastllm_tools.so SHA256 |
| --- | --- | --- |
| 本次新 master 基准 | master-baseline-20261020T033751530535Z | f7abab0ea103b8776baf0d2c1d645a140c76c74600e063ddf4decf278ca8524b |
| 历史 master 构建 | master-release-20261019T232533615525Z | 518076d2d8cf3d74947bae1631bde89fad0f13e7ffc5fdf6ffffc48c675fb482 |
| 请求每秒状态修复版 | inference-only-heartbeat-20261020T024449387374Z | 705479ac72cfcdad2f519d2b15aec04a4b7f5df684dbaf6d1e18c2bbfd4cb3f3 |

三份 SHA 均于本轮重新读取核实。新旧 master 库大小均 112817832 B，但 SHA 不同；本次未做二进制差异归因或可重复构建验收，不把它们说成逐字节一致。当前源码已回修复分支，**不能直接 make 新 master 基准目录**，其 CMake 源仍指向唯一源码 fastllm，会混入当前修复代码；本次产物作为冻结基准保留。

## 4. 新 master 基准的实际验收范围

唯一正式编译目录：/mnt/nvme/LLM/0925/build/master-baseline-20261020T033751530535Z。
原始日志与收据目录：/mnt/nvme/LLM/0925/logs/master-baseline-20261020T033751530535Z。

- 后台 worker 原 PID 869290，已正常退出；正式 make 开始 03:37:56 UTC，03:43:21 UTC 退出 0。
- 显式 CMAKE_CUDA_ARCHITECTURES=75、CUDA_ARCH=75；后台 make -j36 fastllm_tools；Built target fastllm_tools，error: 行 0，编译器进程峰值 68。
- CMAKE_HOME_DIRECTORY 为唯一 fastllm；沿用 USE_CUDA=ON、USE_NUMAS=ON 及既有 SQLite/编译器路径，未改产品源码或默认参数。
- 66 项 CPU 用例：SSD v4 11、P-State 9、startup 5、request 5、user projection 28、terminal 8；0 失败、0 错误、**1 个 skip**。被跳过的是 NativeRawT0Test.test_actual_native_emitter_retains_user_debug_diagnostics，原因 production event probe not provided。本次未补跑该探针，不得写成零跳过或底层原生事件全部验收。
- 另有已有 test_persistent_cache_capability.py 的 CPU 合同检查通过。
- 181 个打包文件与 master 源码核对通过；ldd 无未解析依赖，cuobjdump 实际仅 SM75；仅 CPU 调用存储能力查询得到 0x1c，没有创建模型、打开生产缓存或执行 GPU 算子。
- 日志 configure.log 存在 Conda/system libcrypto 的潜在运行库搜索路径警告；实际 ldd 和 CPU 能力检查通过，不宣称该警告已在真实模型启动中验收。

关键文件：FINAL-BASELINE.json（总收据）、CPU-RESULT.json、CPU-INPUT-SOURCES.json、BUILD-RESULT.json、PACKAGED-FILES.json、joint-cpu.log、persistent-cache-cpu-contract.log、configure.log、build.log、compiler-samples.jsonl、dynamic-dependencies.log、cubin-architectures.log、native-cache-capability-cpu.log，以及前后 Git 状态日志。后台 worker 完整源和逐步事前/事后命令在 baseline_worker.py 与 logs/actions.jsonl。

**初次未编译的失败也保留：**
- build/master-baseline-20261020T033618432175Z、logs/master-baseline-20261020T033618432175Z，原 PID 863569，已退出。
- 同样跑完 66 项，0 failure/0 error/1 skip；新写的 worker 用“有 skip 即失败”的过严条件退出 1，未到 CMake/make，未产生库。
- 修正的是 logs 中的基准验收脚本条件，没有改产品代码。第二目录重跑同一 CPU 批次，接受真实 skip 后只正式编译一次。两份完整日志不覆盖，不把第一次说成产品测试失败或成功完成基准。
- 用户要求不无故复跑，首轮过严脚本导致的重复是本代理额外成本；下一 AI 不为接手重跑这 66 项、77 项或重新构建。

## 5. 启动故障与原请求卡死仍未闭环

完整原始上下文保持在 request-observability-handoff-20261020.md，需完整阅读。当前事实没有被本次 CPU/构建验收改变：

1. SSD/20261019/v4/control.log 为权威缓存对象记录，68973019136 B（64.236 GiB），物理占用 68973035520 B，inode 131727572，本次只 stat，没有整体读取、SQLite 打开或缓存改写。禁止删除、截断、清缓存、生产 Open/RebuildIndex 探查。
2. RebuildIndexBareLocked 调 ReadWholeFile 整文件读入，随后另有 payload 复制，master 与修复分支两个存储文件无差异；这是已证无界内存缺陷，不能因为新 master 能编译就说它已修复。
3. 当前 catalog initialized/catalog_schema/log_bytes 是否触发重建尚未核实；SQLite WAL 必须纳入，只用 immutable=1 会忽略 WAL。没有 CPU 有界复现、分配栈或修复。本代理未把被中断的审计偷偷继续；一次独立审计子代理因模型容量错误未执行任何审计。
4. PID563449 首次 global OOM 有原始内核证据；PID664807 日志停在 warmup:runtime_buffers，RSS 暴涨。02:46:27 UTC 的旧 -j36 构建与该次用户启动重叠，内存混杂影响未量化。此次新 master 基准开始前检查没有模型/编译冲突，不改写旧事实。
5. vision_encode_end 后旧请求卡死仍是另一未解决问题，无同因证明。每秒显示实现不等于修复死锁。
6. 03a74c9a 修复版 77 项 CPU/165 项产物验收的历史范围继续有效；真实推理每秒状态、启动、恢复正确性、输出、并发和性能无损均未完成实际用户验收。B21 20K/s 目标仍未关闭，不能自动恢复性能探索。

本轮新基准**尚无任何实际模型启动结果**；历史 master 曾在空缓存启动成功，不能推广为今天 64GiB 缓存上的保证。

## 6. 本轮交付与响应错误（不推给用户）

- 核查 master 与启动基准之间推进过慢，用户多次追问时尚未开始新编译；已明确承认，不用 Git/旧库核查冒充新基准完成。
- 首次 CPU harness 将预期 skip 误判失败，造成新目录和重复 CPU 成本；失败原记录保留。
- 正式构建实际于 03:43:24 UTC 全部收尾，但当前代理到 03:48:40 UTC 才再次核实并报告完成，反馈不及时；不把这段时间写成编译一直进行。
- 后台 worker 记录是事发时原始记录；本次文档是后来真实时点整理，不回填历史 actions 缺口。
- “产品源码与历史基线相同”仅为已核对范围，不能笼统保证整个项目未受损、模型可部署或所有功能无缺陷。

## 7. 下一 AI 的第一步和权限

先将每一次动作事前写入 /mnt/nvme/LLM/0925/logs/actions.jsonl 并 fsync；读本文、新提示词、旧完整交接、AGENTS/LIMITS/AGENT_HANDOFF/TASK_STATUS 和根 EXPERIENCE 最新记录。只读重核分支/master/status、冻结库 SHA、进程/端口与收据；不要为了证明接手再跑测试或构建。

用户此刻只要求交接；新 AI 核对后由用户指定下一步。若用户决定测试 master，使用本次已完成冻结基准，不默认换到旧库或改任何 SSD/NUMA/L2/批量参数；GPU 启动、warmup 与推理请求永远只由用户发起。若用户要求部署命令，给完整直接终端命令、每个参数一行，并明确未证启动成功；不得自动执行。若用户授权存储修复，先有界 CPU/T0 证明语义和内存再构建，现有缓存仍只读；不得用 64GiB 生产日志整读复现。

源码只进 fastllm；构建仅 build 全新子目录、后台 -j36、显式 SM75，一目录一构建；日志/报告/脚本仅 logs，实机输入仅 测试，启用 SSD 缓存仅 SSD。master 与冻结库保护，57 删除不恢复/删除/暂存；不自动 reset/clean/stash/合并/push、启停/回退/清缓存/换卡。所有历史自动部署授权不适用。

下一入口：[新窗口提示词](master-baseline-next-window-prompt-20261020.md)。本次文档收据及最终本地提交见 logs/master-baseline-20261020T033751530535Z/DOCS-UPDATE-RECEIPT.json 和 DOCS-COMMIT-RECEIPT.json。
