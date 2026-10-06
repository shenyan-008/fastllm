## 用户纠正后的最终仓库目标（2026-10-06）

最终统一仓库与后续开发基准是 `/mnt/nvme/LLM/0925/fastllm` 的 master。`/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006` 是待合入来源仓库，不是最终唯一开发仓库。此前独立分支内已合并，并不表示进入总 master。来源交接点e2930717已完成代码、证据和文档提交；本次纠正提交需一并接收。

目标仓库正由用户指定的统一AI处理其它分支，因此本会话不并发改动其master。先让该AI从来源分支 `feat/qwen38-tp4-pp2-unified-master` 完成正常合并并核验；成功后后续开发切到 `/mnt/nvme/LLM/0925/fastllm`，来源独立目录和旧目录保留备份。不能把“待合入”说成“已经合入”，也不能继续以独立目录为永久开发基准。

# 统一分支验收状态（2026-10-06，设备恢复后）

待合入来源仓库：/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006，分支 feat/qwen38-tp4-pp2-unified-master。可以继续开发；旧分支/旧工作区停止开发、保留历史备份，不删除证据。

Git合并已完成，无未解决冲突。创建基线 d255fcb4；5b8f98cb合入TP5/PP2基础1c730158，f03f5833合入提速491ee9b2。独立clone无objects/alternates，不依赖旧.git。原fastllm未被本轮写入，另一个AI仍在更新master。

设备恢复后的实测：旧未验收情况已被本轮新记录更新。默认、两阶段graph各两轮，每轮短17/长6835输入，各完整输出512，共8请求PASS。每个请求与历史同口径基线逐个核对原生token IDs、文本字节、usage、结束原因，全相等，resource_errors为空；两服务已退出，本轮清理无遗留PID。

对应源码HEAD40f89d67，实际库SHA f229d65bd90ed9ebfcf93f6742a71a40fd15ed3b56d1cd63fd3b79026610f198，core编译源码774b4f9d（后续提交为工具/证据）。证据：gpu-recovered-default-20261006-131442/、gpu-recovered-graph-20261006-132042/、recovered-default-comparison.json、recovered-graph-comparison.json。本地historical-reference-ch128-mtp1保存原生输出对照及provenance，后续比较不再依赖旧目录。

默认长预填充第一/第二轮255.89/349.92tok/s；长输出21.59/21.76tok/s、短输出23.18/23.43tok/s。graph长预填充254.88/347.99tok/s；长输出42.23/45.10tok/s、短输出44.19/44.79tok/s。均ch128/MTP1，不合并不同配置的最佳值。首轮较慢、第二轮恢复，不能单凭首轮宣布确定合并退化，原因仍需profiling。2000/100目标未达到。

早期Xid79脱总线失败原始记录仍在gpu-default-ch128-mtp1/。其root_cause仍UNDETERMINED，恢复后pass不等于已解释根因。不自动reset/重启、不绕UNKNOWN门禁。

新增继续开发提交：f9cda691迁移P2P脚本与本地二进制（binary ignored，本地SHA已记录）；99a3ca79修复审计确认的GGUF提前上传/释放与norm重复offset问题。GGUF补丁重新SM75/-j36编译通过、error0；qwen4_gguf及qwen4_streaming_norm两项CPU回归通过，见gguf-fix-validation.json。新库SHA 0d8a1abfd304a720a272a2c6b0f68f8d2a99210fd691fcbc4c1e1d3457b023c0。统一AI正在原fastllm编译，本轮未在此期间复跑新补丁库GPU速度。NVFP4前述8请求证据先于该GGUF补丁，不可混淆测试对应提交/库。真实GGUF+PP2未做端到端验收；延后加载有更高CPU内存峰值。

范围限制：PP2未完整适配master paged servingCache的双stage预留/枚举；已有SSD-disabled CloseAdmission stub兼容问题需独立修。NVFP4输出测试不能代表所有SSD/GGUF/设备组合已验收。

统一合并AI提示词：MERGE-AI-PROMPT.md。它应从本新仓库分支正常merge到当前统一master，不重新启用旧开发分支、不整文件覆盖新主线能力。

交接索引已更新：根AGENT_HANDOFF.md/CURRENT_STATE.md/TASK_STATUS.md，旧根文档归档documents-before-final-handoff/；研究快照historical-research/与当前RESEARCH-CURRENT.md；新窗口开发提示CONTINUE-PROMPT.md。历史Triton3.2依赖尚未迁入，新库GPU补验仍为下一步。交接环境见handoff-environment-snapshot.json，为快照不代替现场门禁。
