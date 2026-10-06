# 部署加载提速执行与验收（2026-10-05）

目标：在固定 TP5×PP2、MTP1、8K、SM75、cuda_slab0 等配置下，保留实测最快且可靠的版本；启动时间为日志 startup.ready elapsed_ms，用时越低越快。

本轮执行授权：用户“后续一律免批准，直到给我速度最快的成品”。允许任务内修改、编译、门禁实机、逐轮落盘和较慢/失败候选回到最佳；模型数据绝对只读，外部进程不可控制，commit/push/master合并不属于任务。

步骤锚：
1. 已保存当前验证版完整工作区diff、所有已改文件及lib；确认预算、规则、错误经验与实际库来源。
2. 补一次当前16MiB版本的GPU/RSS/磁盘运行期采样、严格GBK的prompt长prefill与短算术请求。不是重测已知基准，以取得此前未覆盖的内存与新输入参考为目的。
3. 源码只改竞技场块大小16→64MiB；同时恢复默认关闭split及加载未归属计时，不改变数据路径。完整make -j36 fastllm_tools，SM75沿用cache，不重跑cmake。
4. 所需十卡任一有计算PID/显存/利用率则等待，实际启动必须使用 tools/tp5/run_snake_test.sh，服务收尾只SIGTERM本次进程树。
5. 每个更快候选必须通过蛇content UTF8字节一致、usage17/529/512和finish_reason=length；短算术返回391；长输入按真实tokenizer控制8K内，严格解码，无替换字符/NUL/明显异常，参考字节比对；CUDA错误、OOM和保护门禁失败均不采用。
6. 每轮保存 ready_ms、load/upload分解、libSHA、固定命令、输入/输出、RSS/GPU峰值、外部争抢和逐轮判定；慢版/错误不覆盖已有证据，明确REJECTED/INVALID。
7. 依据新计时只改一处已量出大头，再完整实测；最终恢复/保存速度最优合格的source+lib快照，记录可回放启动入口与历史，更新 CURRENT_STATE/EXPERIENCE/TASK_STATUS/AGENT_HANDOFF。

历史交接基准：arena16 ready235884ms，load223636ms，upload_split50325375us，compact_read86251469us，主机预算peak1481068544B。
原权重 /mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4；实际使用本副本 build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so（locked-command中PYTHONPATH指定）；不是修改安装环境。
prompt路径 /mnt/nvme/LLM/0925/测试/prompt.txt：15903922B、原始SHA3374356b160d51116578159403702246083b07d175541564dcab554ae763a890；UTF8严格解码失败，GBK严格解码成功，无替换字符。

回退提示：只从本轮evidence/baseline-arena16/sources恢复本轮改变的具体文件与lib，核对SHA，不用git checkout HEAD，不删证据，不改提交历史。后续每个成功候选保存独立快照，失败只回最近最佳。
