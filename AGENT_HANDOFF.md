# 当前生效状态：已在fastllm内新分支完成合并

开发仓库：/mnt/nvme/LLM/0925/fastllm。当前分支：feat/qwen38-tp4-pp2-unified-master-in-fastllm。代码合并提交：e6591380c6fb3427afbf1f53836b9a52c45b6c2e。本分支从当时master=44bf7e60建立；master引用仍为44bf7e60006e5bd1e8f682acac4706f39959e494，没有直接把master快进。原本同名未跟踪方案已在1de58fca保存，保留其它未跟踪备份和嵌套工作区。

已核验8eb81f11（384附近MTP崩溃修复）、da5c8955（Flash-Next部署加载优化）、c461d435（全部来源交接点）均是本合并提交祖先，无未解决冲突。src/models/qwen3_5_persistent.inc等master持久化核心文件保持master版本。后续就在fastllm此分支开发；独立unified目录和旧tp5目录仅历史备份。用户要求是“master新建分支再合入”，该操作已完成，不能再说尚待合入此分支；将新分支进一步合进master仍由用户的总统一流程处理。

当前合并后的fastllm库尚未重新构建/运行回归。历史来源的8个完整512请求PASS和GGUF补丁2CPU通过是来源版本证据，不能冒充e6591380在本工作区已验收或借原build-fastllm库测速。下一步用本分支自己的build-unified-sm75（SM75/-j36）编译、核验库SHA/maps，再短17/长6835各完整512的默认与双stagegraph回归。当前2000/100目标仍未达到。

正式续接入口：evidence/tp4-pp2-unification-20261006/CONTINUE-PROMPT.md。合并事实：IN-FASTLLM-MERGE.json。下方继承文字仅参考技术与历史证据，若提到旧来源开发目录/未合入状态/旧库SHA作当前库，以上本段优先。

## 用户纠正后的最终仓库目标（2026-10-06）

最终统一仓库与后续开发基准是 `/mnt/nvme/LLM/0925/fastllm` 的 master。`/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006` 是待合入来源仓库，不是最终唯一开发仓库。此前独立分支内已合并，并不表示进入总 master。来源交接点e2930717已完成代码、证据和文档提交；本次纠正提交需一并接收。

目标仓库正由用户指定的统一AI处理其它分支，因此本会话不并发改动其master。先让该AI从来源分支 `feat/qwen38-tp4-pp2-unified-master` 完成正常合并并核验；成功后后续开发切到 `/mnt/nvme/LLM/0925/fastllm`，来源独立目录和旧目录保留备份。不能把“待合入”说成“已经合入”，也不能继续以独立目录为永久开发基准。

# 当前交接：Flash-Next TP4×PP2 推理优化（2026-10-06）

当前任务是 Qwen3.8-Flash-Next-NVFP4 的预填充与完整输出加速，目标分别至少 2000 / 100 tok/s。用户要求优先两个 PEX 组各 TP4、组合 PP2，并已要求版本统一；不要切回旧 27B 部署任务。

待合入来源仓库 `/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006`；分支 `feat/qwen38-tp4-pp2-unified-master`。进入后先执行 `git status --short`、`git branch --show-current`、`git rev-parse HEAD`。本交接为文档提交，不改变已编译源码。核心代码提交 `99a3ca7989cf669c534dbe08f85697e9c14265e6`，之后的提交为验收证据/交接；不要把旧工作区 HEAD 当当前版本。

开始时按顺序读取：本文件、CURRENT_STATE.md、TASK_STATUS.md、evidence/tp4-pp2-unification-20261006/STATUS.md、RESEARCH-CURRENT.md、CONTINUE-PROMPT.md。再读 AGENTS.md、EXPERIENCE.md相关ERR、LIMITS.md及上级 DATA_PROTECTION.md。旧根交接已完整归档至 evidence/tp4-pp2-unification-20261006/documents-before-final-handoff/，其中旧目录/旧任务说明不再是当前开发指令。

Git合并确实完成：创建基线 fastllm/master=d255fcb4；5b8f98cb合入旧TP5/PP2基线1c730158；f03f5833合入推理提速491ee9b2；f9cda691迁移P2P工具；99a3ca79修复GGUF合并加载顺序；04610889记录8个完整输出回归与交接。完整历史在本独立clone，无objects/alternates，origin只从原fastllm读取且push禁用。原fastllm由另一AI统一合并，本会话不写其源码/refs/build。需要统一合并时交给该AI读取同证据目录 MERGE-AI-PROMPT.md，不能把当前分支冒称已经进入master。

验收有两个版本，不能混淆：
- 40f89d67对应库 `f229d65bd90ed9ebfcf93f6742a71a40fd15ed3b56d1cd63fd3b79026610f198`：NVFP4默认与双stage graph各两轮，每轮短17/长6835输入、每请求完整输出512，共8请求PASS；原生token IDs、文本字节、usage、finish与旧同口径基线完全一致，resource_errors为空。见recovered-default/graph-comparison.json及各run report/manifest/library-maps。
- 99a3ca79当前库 `0d8a1abfd304a720a272a2c6b0f68f8d2a99210fd691fcbc4c1e1d3457b023c0`：SM75/-j36构建通过，qwen4_gguf与qwen4_streaming_norm两项CPU回归通过；GGUF补丁之后的新库尚未做NVFP4 GPU回归。真实GGUF+PP2也没有端到端验收。见gguf-fix-validation.json。上一窗口因原fastllm另有编译没有同时跑速度，现在必须重新查现场，不能把旧“正在编译”当实时事实。

下一步先由统一AI合入目标fastllm/master，再用目标源码自己的构建补默认和双stage graph的短+长完整512回归，再定位首轮预填充较慢，随后继续算子/通信优化。基础命令见CONTINUE-PROMPT.md。当前普通配置ch128/MTP1热轮约350prefill、22decode；graph热轮约348prefill、45decode，目标未达到。历史其它chunk/MTP数字只作参考，不是当前库成绩。

强制口径：物理0,1,2,3 + 5,6,7,8，进程逻辑0–7，PP组cuda:0,1,2,3;cuda:4,5,6,7；NVFP4原模型，atype float16，KV fp8_e4m3，greedy，MTP1，chunk128，prefix_cache=false，8K上下文，每请求完整512输出。不能只测prefill/max_tokens=1，不能关闭MTP、偷偷变采样/精度/cache/context凑数字。

运行前确认十卡查询完整、无外来计算PID，所用卡显存/利用率为零，端口18107空闲；CPU没有并行编译或测速。UNKNOWN拒绝运行。只用tools/tp5/audit_tp4.py及自有PID身份清理；每轮commit/diff、库SHA/maps、请求和完整输出、原生tokens、resources、cleanup落盘。任何构建显式SM75、36线程，同build禁止并发，运行期间不得覆盖库。模型/mnt/nvme/Qwen/和草稿/mnt/nvme/z-lab/严格只读。可使用子代理、业界方案和联网；既有用户授权在任务内有效，无需反复询问。

早期长prefill失败发生Xid79，GPU0–4掉总线；之后恢复并跑通8请求，但根因仍未确定，不能说与应用/合并绝对无关。保留gpu-default-ch128-mtp1/kernel-first-failure.log等证据；不要自行reset GPU/重启系统。交接快照十卡全0、无GPU计算PID（handoff-environment-snapshot.json），是时间快照，不是下次的门禁。

未完成能力：GGUF+PP2真机及内存峰值；PP2 master paged servingCache双stage预留/枚举；SSD-disabled CloseAdmission stub兼容；Nsight两次尝试没有有效kernel breakdown。历史Triton3.2实验依赖不在新tools/tp5/deps/triton32，直接加--triton会缺依赖/误用环境3.8；先在新仓库准备独立3.2并预编译、校验dispatch。详见RESEARCH-CURRENT.md。不要回旧工作区开发，不删除旧未跟踪历史证据。

交接版本标签：`handoff/qwen38-tp4-pp2-unified-20261006`。标签指向最终交接文档提交；后续开发可能推进HEAD，开始时同时核对tag和HEAD，不能checkout旧tag覆盖新改动。
