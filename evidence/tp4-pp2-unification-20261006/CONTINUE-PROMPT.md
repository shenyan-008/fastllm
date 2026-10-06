你接手 Qwen3.8-Flash-Next-NVFP4 推理优化及版本统一任务。先纠正仓库目标：最终仓库是 `/mnt/nvme/LLM/0925/fastllm`，应将本轮独立来源分支合入它的最新master，合并成功后在那里继续开发。独立来源目录仅待合入/备份，不能作为永久唯一开发仓库。

来源：/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006
分支：feat/qwen38-tp4-pp2-unified-master
代码/验收交接点：e293071794965ed1666853773b3d631860b341f5；其后仓库目标纠正文档也需合入，实际最新HEAD用git rev-parse获取。
目标：/mnt/nvme/LLM/0925/fastllm 的当前master。纠正时master=44bf7e60，尚未含e2930717，可能继续推进，不能用过期HEAD强行覆盖。

用户指定的统一AI正在目标master合并其它分支。若你就是统一AI，按同目录MERGE-AI-PROMPT.md正常fetch/merge来源并解决冲突，保留当前主线SSD等能力和来源TP4/PP2提速成果；若你是接续优化AI，先读取统一AI的合并结果并核验来源祖先，不与其并发写master；没有合并证据时明确报告“尚待统一AI合入”，不要猜测已完成。

完成目标合并后重新读取目标AGENTS.md及来源AGENT_HANDOFF.md、CURRENT_STATE.md、TASK_STATUS.md、evidence/tp4-pp2-unification-20261006/STATUS.md、RESEARCH-CURRENT.md、gguf-fix-validation.json及两份recovered比较记录。合并后的根交接应整合其它任务，不能用本来源单任务文档覆盖其他成果。

关键状态：前库8个完整512token的NVFP4默认/双stagegraph请求通过，token/text/usage/finish一致；最新99a3ca79源码对应来源库0d8a1abf只构建与2项CPU回归通过，新库GPU补验未做。目标master合并后会产生新的源码基准，必须在目标仓库独立build SM75/-j36并核实新库SHA/maps，不能沿用来源旧库声称目标master已验收。

合并后第一步补目标库默认和双stagegraph短17/长6835、完整512输出回归；再继续prefill2000+/decode100+优化。配置TP4×PP2，物理0,1,2,3+5,6,7,8，greedy/MTP1/ch128/8K/prefixfalse/float16/KVfp8；两组PEX各TP4组合PP2。目标未达到，用户允许子代理、联网及成熟业界方案。测试入口tools/tp5/audit_tp4.py按脚本所在项目定位ROOT，合入后应自动取目标build-unified-sm75/tools，检查实际maps；若整合AI更改构建路径，需要明确适配并核验，不能偷偷借旧库。

运行前现场确认GPU完整查询、0显存/0利用率/无外来PID、18107空闲、没有编译或其它测速；UNKNOWN拒跑。只停止身份核验为本轮自有PID。模型/mnt/nvme/Qwen/和草稿/mnt/nvme/z-lab/只读；不删除历史、reset、重写历史或push，不自行GPU reset/重启。早期Xid79故障根因未定，恢复后pass不等于软件绝对无关。

完整既有调研、测试命令与历史资产请参考 CONTINUE-PROMPT-before-master-target-correction.md，但其中“唯一开发来源目录”“不写原fastllm”与“先在来源复验”的旧工作区选择已由本提示覆盖。其算子/通信瓶颈、固定测试口径、库验收边界、资源门禁继续有效。当前主要候选groupedNCCL、SM75sparse gather、HC复制、MoE640/TP4不均、GDN/PLE、串行PP；Triton3.2依赖尚缺，不直接--triton；真实GGUF+PP2、PP2paged servingCache、SSDdisabled stub仍未验。

直接延续进度，先处理统一合并状态，再在目标仓库验证和优化。不回旧27B任务，不只测prefill或max_tokens=1，不声称已达到2000/100。
