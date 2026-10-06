# 当前生效状态：已在fastllm内新分支完成合并

开发仓库：/mnt/nvme/LLM/0925/fastllm。当前分支：feat/qwen38-tp4-pp2-unified-master-in-fastllm。代码合并提交：e6591380c6fb3427afbf1f53836b9a52c45b6c2e。本分支从当时master=44bf7e60建立；master引用仍为44bf7e60006e5bd1e8f682acac4706f39959e494，没有直接把master快进。原本同名未跟踪方案已在1de58fca保存，保留其它未跟踪备份和嵌套工作区。

已核验8eb81f11（384附近MTP崩溃修复）、da5c8955（Flash-Next部署加载优化）、c461d435（全部来源交接点）均是本合并提交祖先，无未解决冲突。src/models/qwen3_5_persistent.inc等master持久化核心文件保持master版本。后续就在fastllm此分支开发；独立unified目录和旧tp5目录仅历史备份。用户要求是“master新建分支再合入”，该操作已完成，不能再说尚待合入此分支；将新分支进一步合进master仍由用户的总统一流程处理。

当前合并后的fastllm库尚未重新构建/运行回归。历史来源的8个完整512请求PASS和GGUF补丁2CPU通过是来源版本证据，不能冒充e6591380在本工作区已验收或借原build-fastllm库测速。下一步用本分支自己的build-unified-sm75（SM75/-j36）编译、核验库SHA/maps，再短17/长6835各完整512的默认与双stagegraph回归。当前2000/100目标仍未达到。

正式续接入口：evidence/tp4-pp2-unification-20261006/CONTINUE-PROMPT.md。合并事实：IN-FASTLLM-MERGE.json。下方继承文字仅参考技术与历史证据，若提到旧来源开发目录/未合入状态/旧库SHA作当前库，以上本段优先。


本轮成果已在目标fastllm内分支合并；总统一AI应审阅本分支feat/qwen38-tp4-pp2-unified-master-in-fastllm并按用户总体安排合回master，而不是再fetch旧来源重复整合。核验实际HEAD，保持本分支后的新成果和master后续更新，正常merge、不要整文件取旧版覆盖。
## 用户纠正后的最终仓库目标（2026-10-06）

最终统一仓库与后续开发基准是 `/mnt/nvme/LLM/0925/fastllm` 的 master。`/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006` 是待合入来源仓库，不是最终唯一开发仓库。此前独立分支内已合并，并不表示进入总 master。来源交接点e2930717已完成代码、证据和文档提交；本次纠正提交需一并接收。

目标仓库正由用户指定的统一AI处理其它分支，因此本会话不并发改动其master。先让该AI从来源分支 `feat/qwen38-tp4-pp2-unified-master` 完成正常合并并核验；成功后后续开发切到 `/mnt/nvme/LLM/0925/fastllm`，来源独立目录和旧目录保留备份。不能把“待合入”说成“已经合入”，也不能继续以独立目录为永久开发基准。

你接手本轮 fastllm 版本统一合并。请从当前 master 合并下列独立仓库的分支，最终统一到 master；不要从旧 fastllm-tp5-pp2 再起一套分支。

来源仓库：/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006
来源分支：feat/qwen38-tp4-pp2-unified-master
来源 HEAD：执行 git -C <来源仓库> rev-parse HEAD 获取最终值（验收证据提交也包含在分支内）。

该分支在独立 clone 中创建，创建基线 fastllm/master=d255fcb42ef92b3e0fc7931f3601ff860e58a969。本轮没有写原 fastllm 工作树或 refs。原 master 由其他 AI 继续演进，请按你现在的 master 解决后续冲突，不能把创建基线冒充最新 master。

已合入：
- 5b8f98cb：fastllm-tp5-pp2 基础 1c730158。
- f03f5833：PP2 候选边界修复、可选 CUDA event profiling、Stage0 persistent CUDA graph，来源 491ee9b2。
- f9cda691：历史 P2P 工具运行路径改为新仓库本地；复制二进制是 ignored 本地资产，重新克隆需要自行构建/迁移，provenance 保存 SHA。
- 99a3ca79：GGUF 任务在读取 payload 前标记，PP2 延后上传避免 restore 前释放 CPU 数据，GGUF norm 不重复 +1；包含 CPU 回归。

请采用正常 merge，保留两侧历史和官方能力。可先在你的目标仓库 fetch 这个本地分支，合入临时整合分支审查，再依照用户授权进入 master。不要 cherry-pick 单个 merge 提交替代完整合并。

冲突处理必须保留 master 的 SSD v4、后台恢复/排空关闭逻辑、GGUF 与纯 TP 接口；参考来源 evidence/tp4-pp2-unification-20261006/parent-resolutions.json。不可以整文件选旧 TP5 版覆盖当前 master。官方 Qwen4 MTP 概率参数与 GGUF 标记/布局恢复顺序需要保留。

验收请先读同目录 STATUS.md、recovered-default-comparison.json、recovered-graph-comparison.json 与 gguf-fix-validation.json（GGUF修复后的构建和CPU测试通过，新库未在原fastllm并行编译期间做GPU复测）。早期 Xid79 掉总线失败记录必须保留，设备后续已恢复并完成默认/graph 两轮各短17与长6835输入、每次完整512输出，共8请求。原生 token ID、文本、usage、finish 与历史同口径基线完全一致。不要将历史其它 chunk/MTP 组合速度当成当前合并版本成绩。

回归固定物理GPU 0,1,2,3 + 5,6,7,8；每组 TP4，组合 PP2；float16、NVFP4原模型、KV fp8_e4m3、greedy、prefix_cache=false、MTP1、chunk128、8K上下文、每请求完整输出512。入口 tools/tp5/audit_tp4.py。任何 GPU 查询不完整为 UNKNOWN，拒绝运行；保证0显存/0利用率/无外来GPU进程，无编译与测速并行；只清理本轮自有PID。构建显式SM75、36线程。模型目录只读。

已知范围限制：真实 GGUF+PP2 尚未完成端到端验收，其延后 CPU 加载会增加主机内存峰值；PP2 尚未完整适配 master 的 paged servingCache 预留/枚举；旧SSD-disabled CloseAdmission stub兼容问题尚需独立处理。上述能力不能用 NVFP4 输出回归代替验收。

性能目标仍是预填充2000+/输出100+，当前未达到。后续优化仅在新分支工作，旧目录只留历史备份，不删除历史原始证据。

续接开发入口：根AGENT_HANDOFF.md和同目录CONTINUE-PROMPT.md；根状态已从旧27B任务更新，旧原文在documents-before-final-handoff/。完整调研资产位于historical-research/，当前实施进度为RESEARCH-CURRENT.md。

交接检查点标签：handoff/qwen38-tp4-pp2-unified-20261006。合入总master时，根状态文档需与其它分支的任务索引整合，不能用本分支单任务状态覆盖其它已验收成果的交接。

本次纠正优先级：最终开发切至目标fastllm/master；来源目录只待合入和备份。合并成功后请更新目标任务交接，记录目标最终merge HEAD和新构建SHA，并通知接续优化AI；不能仅交付来源独立分支就称用户统一目标完成。
