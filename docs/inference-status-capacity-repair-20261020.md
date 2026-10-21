> **2026-10-21 最新状态已覆盖本页旧现场：空转与GPU波动未闭环。** [最新完整交接](snapshot-copy-repair-handoff-20261021.md) · [新窗口完整提示词](inference-stall-next-window-prompt-20261021.md)。84af5260快照并行候选CPU/SM75/-j30构建通过但未部署/实测；最新f2010a82文本长停顿未修复。当前旧包36371/8080/GPU0–4，旧master51097和5–9计时版299295已不在，监控已结束。下方“当前/运行/未部署/监控”按所属历史时间理解。

> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

> **2026-10-20 最新 user 显示交付：** [终端精简与 en/zh 切换](user-terminal-compact-20261020.md)，代码23928787。68项CPU/CLI/实际raw回放通过；资源诊断全部留debug/raw，user每秒仅阶段/速度/token，容量另行。新增 --user-language en|zh，仅user固定标签生效。新独立显示脚本 build/user-view-compact-20261020-r1/terminal_colorizer.py；原生库4d7a66bb保持，运行实例未切换。

# 推理阶段与缓存容量显示修复（2026-10-20）

当前阶段：完整实现、CPU/T0、构建与产物检查已完成；未部署，真实 GPU 与端到端表现未验收。下文中间阶段及失败按原时点保留。

## 本批边界
- user 每秒展示原生阶段/测量、L1 占用与空闲 token 槽位、L2/SSD 配额余量与有范围的资源快照。
- Callback、events/s、回调侧速度、旧 scheduler 窗口与原生累计均速的周期日志保留在 debug/raw。
- 原生平均解码速度仅在结束汇总显示；API 完成事件仍在工具事件之后。
- raw 是唯一事实源；user 不查询缓存、不计时、不作数值加减或推算。
- 不修改分块、模型算法、缓存身份、迁移/持久化策略；不增加 GPU 同步。
- L1 统计所需 full-attention K/V/TP 池的限制槽位，不把物理副本相加为 token；空闲与可回收页分开。
- L2 读取实际池 bytes，独立于 spill 诊断开关。
- SSD 每秒观测使用新只读 CapacityObservation。既有 CapacityStatus 的 LiveBytes/LiveCheckpoints 会 DrainForRead，不用于心跳。
- SSD 余量表示物理 control.log 相对实际配额的余量，保留 inflight 原始字段；不承诺余量等于某次写入必定获准。
- GPU 按 CUDA_VISIBLE_DEVICES 和 PCI/UUID 解析服务范围；无法可靠解析则 unknown，不以全机代替。
- pending/stale/busy/disabled 明确展示，禁止伪造 0 或把旧值冒充当前值。

## 验收安排
完整实现后统一执行 CPU/T0、已有真实 raw 回放、默认 off、加载透传、原值/顺序/颜色与日志完整性检查；通过后后台一次 SM75/-j36 构建和产物检查。
可提前复现判定：上述计数、时钟、容量、投影与 GPU 选择均可 CPU/T0 复现，先提前复现；真实 GPU 分块完成、模型输出和端到端表现留给用户发起的受控 T1。
不借本批处理缓存失效根因、长上下文性能或旧缓存清理。

证据目录：logs/inference-status-repair-20261020-r1/。当前运行服务与旧库保持。


## 联合验收首轮实际结果

记录时间：2026-10-20T10:49:41.919749+00:00。67 项运行，65 通过、2 测试夹具断言失败、0 error、0 skip；原生容量/状态/ABI T0 和真实 raw 回放通过。生产构建未启动。失败原始证据 JOINT-CPU-RESULT.json 与 joint-background.log 保留。

两项测试问题：user/debug 两次独立采样的 sample age 相差 1ms，不应要求独立快照逐字相等；请求 ID 后缀 capacity 被宽泛的标签排除断言误判。现固定同一资源快照并限定实际容量标签，只复核这两项，不重跑已通过整套。

现场快照：8080 已无监听，本代理未启停，退出原因未知；不得自动重启。


## CPU/T0 验收收尾

记录时间：2026-10-20T10:50:56.854000+00:00。生产代码检查点 742a2fda，测试夹具检查点 c2136f1d44e4ff1dd5ca795edb7fc82c8464c26c 固定观测验收快照并收紧容量标签断言。首轮 67 项：65 通过、2 夹具断言失败；固定输入与标签范围后仅复核两项，2/2 通过，原 65 项不重跑。原生实际函数/容量 getter/公开 ID ABI、零跳过原生发射器和真实 raw 无损回放有通过证据。CPU-ACCEPTANCE.json 汇总首轮与定向复核，首轮失败不改写。当前仅 CPU/T0 范围通过，真实 GPU 进度/输出/性能未验收。

下一步：独立 build/inference-status-repair-20261020-r1，一次后台 SM75/-j36 构建与产物检查；不启动服务或代发推理。


## 首次生产构建失败与定向修正

真实记录时间：2026-10-20T10:56:36.546581+00:00。首次 make -j36 编译 qwen3_5.cpp 失败：GetCacheCapacityObservation 直接访问了 Qwen35PersistentCache 的私有 store；原生 T0 的 stub 未模拟访问限制，属于实现/探针遗漏。已停止本次未完成的构建进程，峰值编译器 68；仅终止 cwd 为本 build 的进程，未启停服务。

修正为 Qwen35PersistentCache::CapacityObservation 公开只读封装，保持 store 私有；受影响 CPU 探针改为编译该实际封装并将 stub store 声明为 private。先定向复核实际 getter/ABI，然后在同一独立 build 续编译；首轮 make.log/BUILD-RESULT.json 原样保留，不无变化重试。


## 公开 getter 修正后进度

记录时间：2026-10-20T10:59:52.126607+00:00。777f0cb9 保持 store 私有，通过持久缓存类公开只读 getter 访问；受影响实际容量函数/封装/ABI T0 1 项定向复核通过，未重跑已通过 67 项范围。正在同一独立 build 续编译，日志 make-r2.log、build-monitor-r2.jsonl、BUILD-RESULT-r2.json；首轮失败证据保留，当前未部署、未启动服务。


## 最终交付收据：实现、CPU/T0 与构建产物通过，未部署

记录时间：2026-10-20T11:04:25.531567+00:00。

| 项目 | 实际结果 |
| --- | --- |
| 源码分支 | feat/inference-per-second-status-20261020 |
| 主实现 | 742a2fda |
| 验收夹具修正 | c2136f1d |
| 持久缓存公开 getter 修正 | 777f0cb9 |
| CPU/T0 | 联合首轮 67 项：65 通过、2 夹具断言失败；仅复核两项，2/2 通过；0 skip |
| 编译修正影响验证 | 实际 native getter/公开封装/ABI T0 1 项定向通过，不重跑其余项 |
| 真实 raw 回放 | 无损保留原始日志；Callback/events/s 从 user 隐藏，原生预填充汇总原值保留 |
| 构建 | build/inference-status-repair-20261020-r1；SM75、make -j36，峰值编译器 71，error: 0 |
| 库 | tools/ftllm/libfastllm_tools.so，112867048 B |
| 库 SHA256 | 4d7a66bbe8d9a07d30d8caf2393086dc87dd5442899d46be561059ac3dd75102 |
| 产物核对 | 165 文件与源码一致，依赖全解析，ABI 存在，cuobjdump 仅 sm_75 |
| 当前服务 | 最近只读核对 8080 无监听；本轮没有启停服务，退出原因未知 |
| 部署/实机 | 未部署，GPU/模型请求 0，真实阶段/容量变化及端到端性能待用户受控实测 |
| 工作区保护 | master 未改；57 项历史 evidence 删除保持未暂存 |
| 用户部署命令 | logs/inference-status-repair-20261020-r1/DEPLOY-COMMAND.txt，bash -n 通过，未执行 |

### 验证边界
- CPU 探针编译实际原生状态/容量/getter/公开封装/ABI 函数，模拟页池和时钟；它不能证明真实 GPU 完成时序、真实迁移或模型输出。
- 真实 raw 回放只证明已有日志无损与投影正确，不伪造原日志中没有的新 request_status 事件。
- 预填充进度来自既有 forward/chunk 返回点，无 GPU 新同步；速度标明 last completed chunk。当前没有新完成样本时 pending，超过 2500ms 为 stale。
- L1 used 包含热缓存、活跃、保留与迁移中的不可空闲槽位；free 是空页，allocatable（可能含可回收 trie）另留 raw。计数按限制 full-attention K/V/TP 池，不是全机显存容量，也不与其他缓存层相加。
- SSD 显示 control.log 物理字节配额余量，inflight 单独保留；非整盘剩余量，也不保证任意 checkpoint 可立即写入。
- 多请求期间资源由进程单例共享；GPU 是服务可见设备级数据，不是请求独占。容量快照逐池 try-lock，busy 不填伪造数值。
- 原本每行 Callback 的方式被原始 request_status 心跳替代为 user；Callback 完整留在 debug/raw。原生累计均速仅结束显示。
- 旧缓存服务/离线 v4_record_length 差异继续关闭；多次请求后缓存失效、117K/256K/B21、旧缓存删除均不在本批闭环范围。

### 失败保留
JOINT-CPU-RESULT.json 是首轮真实失败，AFFECTED-RECHECK.json 是两项夹具修正复核，CPU-ACCEPTANCE.json 合并范围。
BUILD-RESULT.json/make.log 保留首次 private store 访问编译失败；BUILD-RESULT-r2.json/make-r2.log 是实际修正后成功，未覆盖失败。
ACTUAL 编译错误说明探针 stub 没保留 private 限制；现探针编译实际公开封装且 store 保持 private。不能把原始 CPU 通过描述为完整生产编译通过。

下一步由用户按 DEPLOY-COMMAND.txt 指定启动并发起受控短请求，联合观察预填充→解码、L1/L2/SSD 读数、Callback 不进 user、工具先于 Finished。不得为验收发长请求、清缓存或自动重启。
