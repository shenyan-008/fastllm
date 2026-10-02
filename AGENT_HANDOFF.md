# TP5 + PP2 + MTP 独立开发交接

2026-10-01最新入口为CURRENT_STATE.md；MTP k=1 + 8K 正式验收已PASS，但后续k2/4/8、真正流水线重叠、统一预算和集成仍未完成。

## 对象、授权和边界

- 工作副本 `/mnt/nvme/LLM/0925/fastllm-tp5-pp2`，独立clone；分支feat/qwen38-tp5-pp2-mtp；HEAD bb1d41f5149f3e772ddd1c2b06ad7b942e144114，工作区有既有未提交改动，不得reset。
- 用户已明确授权方案/goal/计划内继续修改、编译和实测无需逐项批准。本轮用户“当前空闲立刻马上实测”已实际执行。
- 0–4 TP5跑0–23层及PLE，5–9 TP5跑24–47层、输出头及必开MTP；固定8K先k=1贪婪。
- 原始模型只读；其他源码/SSD副本/master/他人进程不写不控制。记录只落本副本，避免覆盖根目录SSD AI交接。
- GPU间禁止CPU内存中转，允许PCIe主桥；CPU词表查行和SSD PLE行读取属于既定输入路径。
- 根及本副本DATA_PROTECTION.md、LIMITS.md从未建立，已有用户确认，不重复问、不自行创建。无session_search工具，未声称使用。
- 先读本目录AGENTS.md、EXPERIENCE.md的ERR，再检查资源。CPU>50%、编译竞争或他人性能测试时等待重构建；GPU只检查实际所需集合，非零显存/利用率/外部计算PID就等，失败UNKNOWN。

## 可复现证据

1. PLE128 shard真实SSD行读取：evidence/ple-ssd-20261001/real-ple-all-shards-3.log。
2. GPU5–9 TP5直接kernel读取和NCCL：evidence/ple-ssd-20261001/tp5-p2p-probe.log，尚非全部跨组验收。
3. CPU回归：evidence/pp2-implementation-20261001/warmup-fix/cpu-tests-final.log（11/11）和test/basic/test_pp2_runner_result.py（14/14）。
4. 正式PASS证据：evidence/pp2-implementation-20261001/run-20261001-204855/；结果PASS，短391、8154-token返回K314159、超长HTTP400；MTP请求期间6次。
5. RSS峰值约8.63GiB，VmSwap0，PLE_HOST_BYTES0；0→5明确cudaMemcpyPeerAsync、CPU_STAGING0；两stage全rank到23/47层。
6. 新源码修正已重编：BuildWarmupGenerationConfig强制PP2 MTP预热贪婪；ApplyStreamingNormOffset补MTP/PLE偏移；11项C++回归通过。
7. 第一次失败试跑run-20261001-190732保留作历史反证，不能覆盖正式PASS。
8. 脚本finalize_report的14项CPU通过：evidence/pp2-implementation-20261001/warmup-fix/runner-final-green.log；明确区分仅预热MTP与API期间MTP，不凭startup.ready、退出0或缺任一rank判成功。
9. 本轮构建门禁未因WAIT退出，已仅中止自己的会话50315；编译子进程0，库与改前备份一致。错误已追加EXPERIENCE。

## 最新正式验收结论（2026-10-01）

`evidence/pp2-implementation-20261001/run-20261001-204855/result.json` 和
`final-acceptance-20261001.json` 为当前权威结果：`status=PASS`。新库 SHA256
`62705867a835532c07292c26ad425427c49ac79077d5a8ce6f9ef98a5a37626d`；MTP k=1
在请求期间验证6次；短请求返回391，8154-token输入返回K314159且总8161，越界请求HTTP400；
PLE_HOST_BYTES=0、disk_bytes=51200245760，RSS峰值9051056KiB、VmSwap=0；两stage全rank终层23/47，
79次GPU0→5 peer handoff，NCCL direct-pointer通道20条，无fatal error。服务收尾的143退出码是runner
对自有服务发送SIGTERM后的正常清理，不能当作崩溃。

## 当前库与源码

可运行库：build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so；当前SHA256为62705867a835532c07292c26ad425427c49ac79077d5a8ce6f9ef98a5a37626d。正式PASS使用该库，ldd来自fastllm6。

构建仅fastllm6、SM75、--parallel36；CMakeCache中OpenSSL/SQLite来自fastllm6。不要继承comfy或其他构建缓存。构建目录build-sm75/fastllm-defense，TMPDIR用本目录buildtmp。

## 下一步与命令

先严格资源检查，JSON status必须READY，WAIT/UNKNOWN立即退出；检查结果不是预约，启动前立即再查，运行中只管理自己的进程。

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --cpu-only
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --gpus 0,1,2,3,4,5,6,7,8,9
```

资源通过且没有其他重任务时，先用fastllm6环境、项目内TMPDIR完成独立库与相关目标的增量构建：

```bash
/usr/bin/cmake --build build-sm75/fastllm-defense --target fastllm_tools qwen4_mtp_weights_test qwen4_ple_ssd_load_test qwen4_pipeline_layout_test qwen4_shared_embedding_test qwen4_stage_checkpoints_test qwen4_pipeline_boundary_test qwen4_pipeline_inputs_test qwen4_stage1_commit_test qwen4_pipeline_warmup_test qwen4_streaming_norm_test streaming_load_budget_test --parallel 36
env CUDA_VISIBLE_DEVICES= /usr/bin/ctest --test-dir build-sm75/fastllm-defense --output-on-failure -R '^(qwen4_mtp_weights|qwen4_merged_load_frontier|qwen4_pipeline_layout|qwen4_shared_embedding|qwen4_stage_checkpoints|qwen4_pipeline_boundary|qwen4_pipeline_inputs|qwen4_stage1_commit|qwen4_pipeline_warmup|qwen4_streaming_norm|streaming_load_budget)$'
/home/sy/miniconda3/envs/fastllm6/bin/python -B test/basic/test_pp2_runner_result.py
```

通过后核对库SHA/依赖、GPU门禁和18100端口，使用正式配置：

```bash
/home/sy/miniconda3/envs/fastllm6/bin/python -B evidence/pp2-implementation-20261001/retest_pp2_8k.py --mtp 1
```

脚本使用8192限制、贪婪服务/请求默认、RSS24GiB与MemAvailable8GiB保护、MTP实际验证日志及两组终层/peer证据，测试短请求、8100–8160输入和越界拒绝。--skip-warmup仅短诊断，不能作8K验收。

下一个源码审查重点：双stage启动缓存预留、请求失败/取消清理、一致提交、统一加载预算、SM75 BF16真实算子。当前正式k1为串行接力调试/验收链；真正多请求流水线、k2/4/8、统一预算、开放功能和SSD隔离集成尚未完成。

## 回退与恢复

本轮改前源、文档、库、diff与SHA：evidence/pp2-implementation-20261001/warmup-fix/prechange/manifest.json。此前快照cpu-review/prechange-20261001-181104也保留。若回退，只针对本轮改动从对应备份恢复并重新核对哈希，不能git reset丢已有改动或删除证据。未操作提交历史/master。

Goal工具本轮查询返回paused，自动续跑状态不能据摘要猜成active；当前新用户实测指令已执行，任务未完成。
