# 任务状态：Flash-Next TP4×PP2 推理优化与统一交接

- [x] 从创建时fastllm/master=d255fcb4独立clone新建统一分支，未写原项目。
- [x] 合入fastllm-tp5-pp2基础与候选边界/event profiling/Stage0 graph提速提交。
- [x] 解决冲突、SM75/-j36构建、5项CPU布局/边界/读取预算回归通过。
- [x] 设备恢复后，上一库默认+双stage graph各两轮，共8个完整512请求；原生token/文本/usage/finish一致，无资源错误，清理完成。
- [x] P2P工具运行路径迁移，历史基线和调研索引复制到新仓库。
- [x] 审计GGUF初始化标记/restore顺序并修复，当前库构建与2项CPU回归通过。
- [x] 更新当前根状态/交接、研究进度、续接提示词、统一合并AI提示词；旧文档保留归档，中文Git提交。
- [ ] 99a3ca79当前新库补NVFP4默认+双stage graph短/长完整512回归，记录当前库maps/SHA，作为后续性能基准。
- [ ] 定位首轮长prefill约255而第二轮约350的原因，闭合CPU/GPU/磁盘/PP阶段时间；不凭现象猜部署/合并因果。
- [ ] 继续优化prefill与持续decode到2000+/100+；优先单变量chunk、SM75稀疏attention、组allreduce、HC/MoE/GDN/PLE，质量和稳定性同验。
- [ ] 真GGUF+PP2端到端与CPU峰值；PP2双stage paged cache能力；SSD-disabled CloseAdmission stub。
- [ ] 有效Nsight kernel breakdown、长稳定/全场景质量验收；当前没有通过证明。
- [ ] 由统一合并AI将本分支合入它的最新master；本会话仅交付独立分支和MERGE-AI-PROMPT.md。

目标未达到，不能将优化任务标为完成。版本整理与交接本身已完成时以最终git status/HEAD/交接检查记录为准。
