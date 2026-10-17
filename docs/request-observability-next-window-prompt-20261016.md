# 可直接复制的新窗口提示词

最新 user 精简显示 WIP 与失败停止状态以[唯一方案第 15 节](request-observability-contract-20261016.md#15-user-精简显示批次2026-10-17未验收失败即停)为准；本批未构建、未验收，恢复时先处理记录的旧测试断言。

```text
接手 /mnt/nvme/LLM/0925 的 FastLLM 请求观测任务，继续当前分支和未完成进度。

源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
分支：fix/pstate-accesslog-silent-20261015
产品实现：22611e85；相关测试：561950d1；此前回退点：11aa3628。
本次最终交接文档以当前分支 HEAD 为准，先核对 git，不回退、清理或覆盖任何现有改动。

必须先读唯一权威方案：
/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015/docs/request-observability-contract-20261016.md
再读父级和本目录 AGENTS.md、AGENT_HANDOFF.md、TASK_STATUS.md、docs/request-observability-handoff-20261016.md、本提示词文件及 /mnt/nvme/LLM/0925/logs/actions.jsonl。

actions 文件很大，流式定位本任务相关历史和最新记录，不整份输出。每次行动先写 actions.jsonl。读取后执行 git status --short --branch、git diff --check、git log -5 --oneline；再只读核对服务、端口、GPU和库路径，不能依赖历史服务状态。

已经修复并验证：追加图片导致前置文本从L1错误退到SSD的P0。用户真实单图片请求输入42566，L1复用39936，未命中2630，Vision MISS，无SSD恢复，正常完成。已有受控追加图/重复图/换图验收，不重复无变化的已通过测试。

尚未完成：原生推理速度的真实提交token计数、生成阶段计时、Python callback/native字段分离；这三项尚未实施修复和验收，是下一待办。其他缓存显示、raw/user/debug和完整验收缺口及源码锚点见唯一方案第11、14节。先自审，收敛为可合并且不冲突的一批最小改动，再一次性实现和验收。旧测试通过不能证明速度正确。

SSE写出测速、reasoning/answer分账已取消，不做，不再问A/B，不自定义边界、不猜数。

build固定：/mnt/nvme/LLM/0925/build/request-observability-20261016
当前磁盘库SHA256：cb5e0bf05ee483f4477e46e227295f0d74ea08333586cd4d3fe621c030a2e440
需要构建时先完成源码自审、查同目录无其他构建，显式SM75，make -j36 fastllm_tools；无源码变化不重复构建。实机前先判定能否T0/压缩T1提前复现，输入只用 /mnt/nvme/LLM/0925/测试，日志只进logs，SSD只进SSD。

用户部署必须使用唯一方案第13节完整直接命令，保留 SSD/qwen38-observability-off-compat-20261016 和 debug-user-deploy-20261016-r8.server.log/.raw.log、GPU0–4、8080及原容量配置。不要改成脚本、换SSD或带入8192短跑限制；隔离测试现场与用户部署现场分开记录。

旧严格HTTP耗时门禁+0.734%仍未通过，不能宣称零性能回退，不能原样重试该失败路径或擅自放宽阈值。不要直接执行旧p0_supervisor.py的main，它会重跑perf/seed。

禁止修改 fastllm/master、覆盖 build/fastllm-master-pstate-20261014、push/reset/clean、覆盖旧日志/SSD、147456/256000长跑定位及牺牲其他性能换命中。可合并的不冲突改动和测试一次完成；阶段汇报、中文本地Git checkpoint。失败、重复失败、无有效进度或预见性失败立即汇报并停止；真正需要用户拍板时停下来。
```
