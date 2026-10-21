> **追问补充与更正已单独核验：[证据问答与45提交审计](snapshot-copy-repair-evidence-qa-20261021.md)，必须先读。** master用户后续有>=100K/复用/长输出（最大131521），并非只有助手4K；306.425ms是两个边界整个TryRecordPagedCache之和，不是纯linear D2H。两次旧包切换操作者/授权/退出信号未知，5613没有本AI线程现场；不复用GPU/T1授权。

# FastLLM GPU波动、长停顿与快照修复完整交接（2026-10-21）

实际记录时间：2026-10-21T10:59:37.513533+00:00。本文件为本轮最新完整交接，原始历史从 [空转总交接](inference-stall-handoff-20261021.md) 继续读取。用户明确要求换AI接手；本轮交接仅只读核对、更新全部相关文档和中文本地提交，不再实现、构建、部署、启停或发请求。

## 结论与未完成事项

**没有修好并完成GPU验收。** GPU100%↔0%、原生取消后不退出、长期泄漏/性能回退、缓存多次请求后失效均未完整闭环。用户最新2365token请求在2048处长停、之后只到2304；这不是已修复事项。CPU、ASan/UBSan、构建或ready通过均不能替代实机验收。

本轮测到4K请求同步快照共306.424888ms、串行DFlash312.334911ms。快照期间目标卡存在0–1%采样；它们是已测的具体开销，但**不能解释2365token请求约86秒的无终态现场，更不等于所有空转的唯一根因**。SSD写入已在后台，推理线程仍同步准备线性状态/DFlash快照后才能入队；306ms不是SSD物理写盘耗时。

## 源码、分支与保护状态

- 唯一源码 `/mnt/nvme/LLM/0925/fastllm`；开发分支 `feat/inference-per-second-status-20261020`。
- 最新代码提交 `84af52607011ae7b05452725c9d20e58a795295f`（并行复制各卡线性状态快照），文档HEAD以实时git log为准；前置计时代码69e2576f，30线程规则06395657，上一状态文档f2139960。
- master必须保持 `5aeae878cfdd1d2a01ef5c0bc8331ad054a0166d`，提交时间2026-10-20 07:37:57(+08)，不合并、不push、不reset/clean。
- 57项 `evidence/ple-ssd-20261001/` 历史删除必须保持未暂存，不恢复、不删除、不暂存；仅显式文档/本轮文件可提交。
- 后续所有新启动构建统一默认 **-j30 / --parallel 30**，显式SM75，已启动构建继续，不再吃满CPU。历史36实际记录保留。

## 当前实际运行版本（时间敏感，接手必须重核）

最新只读快照 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/handoff-current/SERVICE-SNAPSHOT.json`。可见API **36371**、显示 **36372**，8080，CVD0–4。它们18:51:30(+08)启动，加载的是旧包 `build/debug-evidence-repair-20261020-r1/production`，**不是master，也不是69e2576f，更不是84af5260**。旧库磁盘SHA：`d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d`；maps/环境详见快照。

运行日志：`/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-20261021T104120561036383Z/`。该目录含先前PID5613和后续36371的原始记录，不能把一个log目录等同一个run/PID。PID5613、旧master51097、5–9计时版299295均已不在；助手未执行本轮这两次现场切换，来源不作推断。18081无监听，GPU5–9最近只读为空闲，启动前必须再核。新修复包未部署。

所有独立实验监控已结束；不存在仍每5秒/200ms后台监控的保证。14:49实验监控于14:50:34(+08)结束；09:39的140878也早已到期。日志落盘不等于主动通知。当前旧包的诊断配置、请求内栈权限与预算要重核，不能假定最新watchdog在旧包上存在。

## 用户最新卡住请求：f2010a82（必须优先保留）

完整public ID：`fastllm-Qwen3.8-27B-FP8-27038c5e9cd249059c94bcc5f2010a82`。真实运行PID **5613**，旧debug-evidence-repair包；request_context记录native代码5a4b2d04，CVD0–4、checkpoint interval256。输入2365、media_spans=0（文本请求）、cache MISS。**不能混成4K多模态实验，也不能假称已经在最新84af5260复现。**

10:49:43.563Z收到请求；10:49:45附近2048/2365、1891.865tokens/s，随后反复等待；保存原始日志中后来只到2304/2365，最后10:51:09.664Z仍native_lifecycle=active、prefill、L1busy、GPU max0。匹配190行raw、94行user、86次状态；快照内没有request_finished、没有native_closed。旧PID随后消失，旧TID不能再采；没有这次实时热PC/perf/gdb栈，不能编造根因或终态。

证据全在 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/handoff-current/`：

- `REQUEST-f2010a82-SUMMARY.json`、`REQUEST-f2010a82-REVIEW.json`
- `REQUEST-f2010a82-raw.log`、`REQUEST-f2010a82-user.log`
- `LOG-SNAPSHOT-MANIFEST.json`及raw.log.snapshot/server.log.snapshot/user.log.snapshot（固定前缀、大小/mtime/SHA/偏移，原日志未改）

不能用正常4K或快照306ms否认此长停顿；也不能把L1busy当缓存丢失。根因仍未定位，需接手后按授权拿真实活跃现场，先T0/T1；禁止147K/256K长跑定位。

## 已完成的两侧4K捕获及其失败边界

`/mnt/nvme/LLM/0925/logs/feature-gpu5-9-c1-4k-20261021T064213882437Z/`，最终范围以 **FINAL-RESULT.json + CONCURRENCY-REVIEW.json** 为准，PAIR-RESULT里的passed只是功能完成。

| 项目 | 新分支69e2576f | master5aeae878 |
| --- | --- | --- |
| 物理GPU/端口/当时PID | 5–9 /18081 /299295 | 0–4 /8080 /51097 |
| 输入/输出/缓存 | 4096/256/MISS4096 | 4096/256/MISS4096 |
| native预填充 | 3041.527587ms /1346.691714tokens/s | 3257.384780ms /1257.450463tokens/s |
| 排除的视觉 | 3668.311627ms，embedding冷 | 41.693389ms，embedding热 |
| SSE/API | DONE/ok | DONE/ok |
| native_closed证据 | 有 | 该master遥测未证明 |

新分支两块target调用2266.561546ms、draft312.334911ms、checkpoint306.424888ms、其他156.206242ms。计时是**host调用墙钟，不加CUDA同步，不是独占kernel时间**。目标5–8在非视觉预填充窗0–100%，时钟1590MHz；master目标同样有0–100%，时钟样本1065→1590MHz。

GPU命令请求200ms，十卡共1431行CSV；实际GPU5采样间隔中位约349ms，逐卡顺序读取、NVML驱动窗口，不能冒充原子200ms瞬时值。`RUNTIME-ANALYSIS.json`、`PREFILL-COMPONENTS.csv`、原始CSV/SSE/输入manifest均保留。

**全现场单并发未满足**：助手两条测试顺序发送、并发1，但master另有用户请求2687f35c…6b7942b，从14:49:22.972到14:50:02.187，与新分支整个11.014秒重叠。助手在candidate前只查candidate活跃请求，漏查master；此检查错误已承认并记录，不推给用户。不同输入片段、物理卡组、视觉冷热、时钟状态也不同，不能报严格A/B收益；性能gate=false、全程100%gate=false、不自动重跑。

更早master一条4K=1354.440tokens/s，位于logs/master-single-c1-4k-20261021T045442285711Z。历史1600+参照未做受控同条件A/B，目标不下调；不可把target子段分母替换native完整分母来抬速度。

## 是否原有问题

保留master5aeae878的源码本身已有逐层、逐卡 `Qwen35SnapshotCopyCache` /同步D2H，master实测也有利用率下降。此路径不是本轮69e计时新引入。函数历史可追到1b79bf15等更早记录；不同历史修改尚未完成严格因果二分，不能把整个故障简单归为上游或本分支无责。证据 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/MASTER-ORIGIN-REVIEW.json`。

原始ledger超cap全表扫描master也有，3ae254c1的64候选修复仅CPU/旧部署范围成立。新增诊断锁、分配、回溯、每秒容量采样的性能回退仍未排除。最新2365长停顿不因master也有旧路径而免责。

## 新修复84af5260：实现范围与验收状态

只把线性状态快照按来源GPU分组，通过既有 `MultiCudaRunDeviceCallbacks` 并行同步复制；每个Data仍沿原复制函数处理，所有linear worker完成后才标valid；随后做DFlash KV/proposal快照，再发布snapshot、Capture入队、外层paged Record，最后进入下一chunk。保留同token边界、所有权、检查点数量、缓存格式/门槛、DFlash执行顺序和native速度公式；无后台延后活跃状态、无额外保留GPU快照。

变更：`src/models/qwen3_5.cpp`、`test/api/test_qwen35_snapshot_parallel_t0.py`。CPU实际生产planner抽取探针与ASan/UBSan通过：内容/元数据、设备并行/等待后发布、callback不可用fallback、非法来源、单rank失败/异常收尾。**并非实际GPU复制正确性或性能证明**，不能保证消除全部0%样本；draft312ms和其他156ms仍在。

新完整构建：`/mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/production`。18:45:14(+08)真正make开始、18:50:51完成，make-j30/显式SM75/diagnostic symbolsON，error0、100%target、编译器父子进程峰57（不等于57jobs），来源manifest不变。

库SHA256：`de5a618203346d0ab8919a41928fe2e75a12bbfda747818272c4f6b3fd6fc1a9`，171449504字节。18:54:53静态核验通过，166包内资源、5ABI、.debug_line、ldd无缺失、build_info代码84af5260。**未部署、新包模型请求0、未修复验收**。收据：`/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/ARTIFACT-RESULT.json`、BUILD-RESULT.json、SOURCE-CHECKPOINT.json、SOURCE-MANIFEST.json、cpu-planner/RESULT.json、cpu-sanitized/RESULT.json。

## 全部失败必须保留

旧计时阶段两份worker语法错误、编排JS解析错误、初版诊断符号OFF后纠正均保留。4K部署准备的bytes元数据TypeError发生在启动前、GPU CSV8列被误判9列的分析AssertionError发生在分析阶段，均有原失败记录；没有重发请求来掩盖。

本修复阶段 `pgrep` 不支持非捕获正则导致构建前检查失败；v3用str.strip损坏第一条git porcelain前导空格，保护断言失败、未运行configure/make，BUILD-FAILURE.json保留。v4只定向修复rstrip换行，才真正一次configure/make-j30成功。曾把“准备构建”说成“开始构建”，已明确纠正，不允许包装首次全通过或修改失败。

## 授权边界与接续顺序

1. 新AI第一步只读核对分支/HEAD/master、57删除、当前PID/maps/SHA/8080/18081、监控状态和最新requestID。现场有变化即先报告，不自动启停/部署/清缓存/发请求。
2. 先完整读本文件、空转总交接、AGENTS/LIMITS/AGENT_HANDOFF/TASK_STATUS及两份EXPERIENCE末尾。每次行动预先写logs/actions.jsonl并fsync，失败停止对应动作。
3. 用户最新要求换AI完成交接；旧master部署与两条4K批准已用完，**不能据此自动再次运行84af修复包**。用户此前要求每次部署前展示完整命令并确认，仍适用。
4. 新候选待审命令 `/mnt/nvme/LLM/0925/logs/snapshot-device-copy-repair-20261021T070749289981Z/DEPLOY-COMMAND-FOR-REVIEW.sh`，bash-n通过、未执行。仅新build、CVD5–9、独立18081；逻辑TP0–3/draft4；保留SSD20261020、debug/cachedebug、DIRECT_IO0、中文user、其余用户原参数。用户要求0–4作为对照，不控制当前0–4现有服务，也不能称它当前是master。
5. 若后续获准实测，先把双方活跃请求、输入大小/mtime/SHA/编码、实际MISS/复用、时钟/后台负载、请求预算和停止条件冻结；默认仍单并发4K，不自动升8K/32K，不清缓存制造MISS。新修复性能与2365文本长停顿应分别验收，失败先回CPU/T0/T1，不盲重试。
6. 构建只进新build目录，日志只logs，真实输入只测试，SSD只SSD；旧SSD20261019用户已关闭，不重开v4差异、不重建/清理。无合并/push/reset/clean。

## 待处理BUG清单（本轮没有完成）

最新2365文本长停顿；原135K单CPU100%/GPU0与取消后native不退；GPU块间0%与prefill低于历史；本分支诊断开销回退；多次请求后缓存失效与真实来源核对；长期泄漏/并发/长上下文回归；客户端SSE空转与服务端终态不一致。不要把快照局部优化等同这些问题已解决。


## 部署命令与输入数据：完整可读附件

[操作命令与全部本地输入/脚本索引](snapshot-copy-repair-operations-20261021.md) 已包含新修复GPU5–9/18081及master0–4两份完整部署命令、模型/Python/缓存路径、输入大小/编码/哈希、已有4K JSON/token清单、CPU构造/监控/SSE脚本、必须更新的旧PID与单并发防护。新AI先本机读取，不再向用户索要这些已提供内容。以下是新修复的完整命令，和保存脚本逐字一致，尚未执行：

```bash
cd /mnt/nvme/LLM/0925

FASTLLM_BUILD=/mnt/nvme/LLM/0925/build/snapshot-device-copy-repair-20261021T070749289981Z/production
FASTLLM_RUN="/mnt/nvme/LLM/0925/logs/user-deploy-debugrepair-$(date -u +%Y%m%dT%H%M%S%NZ)"

mkdir -p "$FASTLLM_RUN" \
  "$FASTLLM_BUILD/tmp" \
  "$FASTLLM_BUILD/cuda-cache" \
  "$FASTLLM_BUILD/triton-cache" \
  "$FASTLLM_BUILD/xdg-cache"

set -o pipefail
unset FASTLLM_ACTIVATE_NUMA FASTLLM_NUMA_THREADS FT_THREADS

CUDA_VISIBLE_DEVICES=5,6,7,8,9 \
CUDA_DEVICE_ORDER=PCI_BUS_ID \
PYTHONUNBUFFERED=1 \
PYTHONDONTWRITEBYTECODE=1 \
PYTHONNOUSERSITE=1 \
PYTHONPATH="$FASTLLM_BUILD/tools" \
LD_LIBRARY_PATH="$FASTLLM_BUILD/tools/ftllm:/usr/local/cuda-13.4/lib64" \
FASTLLM_OBSERVABILITY_MODE=debug \
FASTLLM_PREFIX_CACHE_LOG_LEVEL=debug \
FASTLLM_PREFIX_CACHE_DIRECT_IO=0 \
FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS=1 \
FT_TOOLCALL_COMPAT_MODE=1 \
FASTLLM_DFLASH_DRAFT_DEVICE=4 \
FASTLLM_CUDA_DFLASH_TP_BACKBONE=force \
FASTLLM_PSTATE_ENABLE=1 \
FASTLLM_PSTATE_REQUIRED=1 \
TMPDIR="$FASTLLM_BUILD/tmp" \
CUDA_CACHE_PATH="$FASTLLM_BUILD/cuda-cache" \
TRITON_CACHE_DIR="$FASTLLM_BUILD/triton-cache" \
XDG_CACHE_HOME="$FASTLLM_BUILD/xdg-cache" \
/home/sy/miniconda3/envs/fastllm5/bin/python -m ftllm.cli server \
  /mnt/nvme/Qwen/Qwen3.8-27B-FP8 \
  --port 18081 \
  --tp 0,1,2,3 \
  --gpu_mem_ratio 0.96 \
  --kv_cache_dtype fp8_e4m3 \
  --prefix_cache_dir /mnt/nvme/LLM/0925/SSD/20261020 \
  --prefix_cache_restore_policy always \
  --prefix_cache_log_level debug \
  --prefix_cache_l2 on \
  --prefix_cache_l2_gb 16 \
  --speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2 \
  --image_embedding_cache 2g \
  --max_batch 8 \
  --model_name Qwen3.8-27B-FP8 \
  --low_gpu_mem \
  2>&1 | \
/home/sy/miniconda3/envs/fastllm5/bin/python -B \
  "$FASTLLM_BUILD/tools/ftllm/terminal_colorizer.py" \
  --mode user \
  --user-language zh \
  --user-log "$FASTLLM_RUN/user.log" \
  --log "$FASTLLM_RUN/server.log" \
  --raw-log "$FASTLLM_RUN/raw.log"
```
