你接手的是正在进行的 Qwen3.8-Flash-Next-NVFP4 推理优化任务，请直接延续工作，不重新开始调研。用户目标：相同T10配置下预填充至少2000tok/s、持续输出至少100tok/s；优先物理PEX0–4中选四卡、PEX5–9中选四卡，各组TP4再组合PP2。必须同时测试prefill和完整512-token输出，禁止只测max_tokens=1。用户已允许子代理、联网、参考成熟业界方案。

【唯一开发位置与版本】
cd /mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006
分支 feat/qwen38-tp4-pp2-unified-master。交接检查点标签 handoff/qwen38-tp4-pp2-unified-20261006。首先git status --short、git branch --show-current、git rev-parse HEAD、git log -6 --oneline核实最新文档提交。核心源码99a3ca7989cf669c534dbe08f85697e9c14265e6；其后记录/文档提交不改变该库。旧fastllm-tp5-pp2和旧build-inference工作区停止开发，只留历史备份；不要删除、reset、改写历史或push。原/mnt/nvme/LLM/0925/fastllm由另一个AI统一其他分支，本任务不能写原项目源码/refs/build。用户将本分支交给统一AI合入master；这是另一条协调任务，不代表本分支已在master。若统一AI之后明确通知已合并，再核对祖先/新master后按用户最新指令迁移，不能自行猜测切换。

【先读这些文件】
根AGENT_HANDOFF.md、CURRENT_STATE.md、TASK_STATUS.md；evidence/tp4-pp2-unification-20261006/STATUS.md、RESEARCH-CURRENT.md、gguf-fix-validation.json、recovered-default-comparison.json、recovered-graph-comparison.json、MERGE-AI-PROMPT.md。读AGENTS.md、EXPERIENCE.md相关ERR、LIMITS.md和上级DATA_PROTECTION.md；用户已授权的本任务工作继续执行，不因历史文档过时权限反复停下询问。
旧根27B交接保存在documents-before-final-handoff/，只作历史；historical-research/RESEARCH.md与all-measured-runs.json是旧HEAD历史实测/来源，不能当新库成绩或当前指令。不要退回27B+DFlash部署任务。

【已完成，避免重复工作】
从创建时master=d255fcb4独立clone新分支；5b8f98cb合入TP5/PP2基线1c730158；f03f5833合入491ee9b2（PP2 candidate边界、可选CUDA event profiling、Stage0 persistent graph）。冲突解决保留master SSDv4、drain/官方接口、GGUF/纯TP；f9cda691迁移P2P工具；99a3ca79修复真实GGUF placeholder标记/PP2先restore再上传/norm不重复+1；04610889记录验收，之后为本次交接文档提交。
上一库f229d65bd90ed9ebfcf93f6742a71a40fd15ed3b56d1cd63fd3b79026610f198（core774b4f9d、运行HEAD40f89d67）已跑默认+双stage graph各2轮，每轮short17和long6835输入完整512输出，共8请求PASS。所有原生token IDs、文本bytes、usage、finish对历史ch128/MTP1基线完全一致，资源错误0；两服务已停，cleanup无剩PID。证据gpu-recovered-default-20261006-131442/及gpu-recovered-graph-20261006-132042/；历史同口径reference已复制historical-reference-ch128-mtp1/，比较不需回旧目录。
上一库默认longprefill255.89/349.92，longdecode21.59/21.76，shortdecode23.18/23.43tok/s；双graphlongprefill254.88/347.99，longdecode42.23/45.10，shortdecode44.19/44.79。首轮慢、热轮恢复，因果未定，不可只凭首轮宣称合并/部署导致下降。

【当前库与准确验收边界】
当前库 build-unified-sm75/tools/ftllm/libfastllm_tools.so。
SHA256 0d8a1abfd304a720a272a2c6b0f68f8d2a99210fd691fcbc4c1e1d3457b023c0。
编译源99a3ca79，显式SM75，36线程，构建exit0/error0；qwen4_gguf与qwen4_streaming_norm 2项CPU测试通过。GGUF修复后的这个库没有GPU NVFP4复测，不要把前库8请求当本库已通过；真实GGUF+PP2也没端到端验证。上窗口最后因原fastllm有其它AI编译没并行测速；交接时只读资源快照十卡0显存/0利用率/无GPU PID，当前必须重新查询，旧“正在编译”不是永久阻塞。

【下一步立刻做】
1. 核验当前commit、working diff和库SHA；查GPU/计算PID/端口18107/所有CPU编译与其他服务，完整查询且空闲才测试。无源码变动无需再编译。
2. 对当前库补默认和双stage graph各2轮，冻结相同plan（short17/long6835、每次512输出），先short通过再long；新唯一out目录。默认完成清理后才graph，不能同时启动。普通全输出基准不要带timing/trace/profile。

默认：
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5/audit_tp4.py --out evidence/tp4-pp2-unification-20261006/UNIQUE_CURRENT_DEFAULT --chunk 128 --mtp 1 --rounds 2

双stage图：
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5/audit_tp4.py --out evidence/tp4-pp2-unification-20261006/UNIQUE_CURRENT_GRAPH --chunk 128 --mtp 1 --rounds 2 --graph --stage0-graph

out必须全新目录；不要覆盖前轮。入口自动冻结物理0,1,2,3+5,6,7,8 UUID、进程逻辑0–7、PP cuda:0,1,2,3;cuda:4,5,6,7，使用新仓库库并核验maps。固定model原NVFP4、float16、KV fp8_e4m3、MTP1、ch128、8K、prefixfalse、greedy、maxbatch1。完整默认命令/env在各run/command.json。脚本进程exit0不必然代表测试成功：必须读report.status=PASS、requests数量、每个native_output_tokens=512、usage和resources、cleanup、librarymaps/SHA，逐个对比native-token IDs、text/finish/usage。

3. 本库回归通过才确立后续性能基准，更新STATUS/任务状态。随后闭合首轮/热轮prefill的CPU/GPU/磁盘与stage时间，普通→诊断→普通校准；不要把NVMe全盘活动当单进程PLE耗时，不为对照擅自全局drop_caches。
4. 在新分支单变量继续ch512/1024/2048、SM75 sparseattention直索引、按TP组拥有的low-latency allreduce、HC/MoE/GDN/PLE融合/预取、长prefill微批重叠。每改一项保存commit/library/dispatch、完整输出和质量，对照真实端到端。目标未达不得说完成。

【调研已有结论与优先候选】
PP两stage串行，prefill无微批重叠；groupedNCCL绕过全局customAR，其单例不能直接两组TP4共用；TP4 MoE640宽因Marlin128对齐成256/128/128/128；HC复制、BF16draft专家fallback、PLE按行SSD/CPU解码是候选。旧event计时target/draft很重但不是exclusive compute，Nsight两次未得有效kernelbreakdown。
SM75 sparse directindexed被arch<80挡住；离线block32/shared40960可编译，block64/shared73728超T10限制，尚未接opt-in或GPU验证。Triton3.8 GDN SM75缺MMA，旧隔离3.2曾在ch2048达912–952prefill，图MTP3旧样本longdecode56.8–57.4/short66.8–67.2；不同配置不能拼最好值，MTP3短第369token分歧必须报告。
新tools/tp5/deps/triton32不在交接中，--triton需先在新仓库独立准备版本与cubin、校验真实dispatch；避免误用环境3.8。旧依赖只可只读迁移，不在那里开发。需要Triton实现时先读本仓库.codex/skills/fastllm-triton-ops/SKILL.md。参考业界vLLM/1Cat/SGLang成熟机制，但外部不同硬件/TP/PP/C/MTP不能证明本机及格线达成；用户已明确比较配置相同，不提供对方源码，不反复追问它。

【已知兼容与事故】
真实GGUF+PP2延后CPU上传提高主机内存峰值；PP2 master paged servingCache预留/枚举只处理Stage0，未完整适配Stage1；SSD-disabled CloseAdmission stub缺接口。分别待修/验，不用NVFP4测试代替全功能验收。
早期Xid79“fallen off bus”GPU0–4故障已记录；恢复后8请求pass不证明根因与软件无关，root_cause仍UNDETERMINED。任何再故障先停止自有服务、保留kernel/resources，不能自行reset/reboot，也不能绕UNKNOWN门禁。

【执行边界与沟通】
模型/mnt/nvme/Qwen/、草稿/mnt/nvme/z-lab/永远只读；不控制外来PID、不写原fastllm、不删除旧证据/目录、不push或重写历史。构建SM75且-j36，同build独占、测速不并行编译。GPU查询不完整=UNKNOWN拒跑；只停核验为本轮自己的PID。每轮commit/patch、SHA/maps、请求全文和完整输出、native IDs/times、资源和cleanup落盘。提交中文，按逻辑拆分，更新交接和任务索引。
先用简体中文简短说明已读取状态、待补当前库回归，随后直接继续。工作超过一分钟给实质进度，不重复承诺或问已授权事项。用户问状态时先直接回答再继续；不要声称已达2000/100。若只能交接说明尚未完成，不能用“完美衔接”掩盖缺失验收。
