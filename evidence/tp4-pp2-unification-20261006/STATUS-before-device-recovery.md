# 统一分支验收状态（2026-10-06）

唯一后续工作区：/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006。分支feat/qwen38-tp4-pp2-unified-master。基于创建时fastllm/master=d255fcb42ef92b3e0fc7931f3601ff860e58a969；merge提交5b8f98cb合入TP5/PP2基础，f03f5833合入提速3提交；已保留master SSD v4、后台恢复、GGUF、纯TP与官方接口。旧工作区仅历史备份，不继续开发。原fastllm由另一AI继续更新，本轮未写其工作树/refs/构建。

独立SM75/-j36构建通过、error0，库SHA f229d65bd90ed9ebfcf93f6742a71a40fd15ed3b56d1cd63fd3b79026610f198，实际maps已核。5项CPU测试通过：候选边界、动态TP布局、bounded读预算、阶段checkpoint/commit、hidden导出。Python drain三个静态检查通过，三个GPU缓存行为默认skip。

GPU回归：默认TP4×PP2（物理0,1,2,3+5,6,7,8）、MTP1、ch128、greedy、8K/prefixfalse。加载与预热通过，首个短请求完整512输出；文本、usage与历史默认基线一致，native decode22.7356tok/s。长6835-token请求只到256/6835后失败，空输出，不能称验收通过。

故障证据：2026-10-06 19:34:34 kernel Xid79“GPU has fallen off the bus”（PCI04/07/05等），GPU0–4随后无法查询；QSA host mirror、cuBLAS status14、cudaErrorLaunchFailure紧随出现。设备故障本身已证实，根因未定，不能排除应用路径/驱动/PCIe/PEX/供电因素。故本轮长回归未通过，不能宣称“绝对没有合并坏”。kernel原始日志、请求、响应、resource、maps、cleanup保留在gpu-default-ch128-mtp1/。

本轮PID187720已退出，无自有服务/编译；18107无本轮监听。5–9可查询为0MiB/0%，0–4 UNKNOWN，不能说十卡全释放/正常。不要对UNKNOWN资源绕门禁，不自作主张reset GPU或重启系统。待设备恢复后，用本工作区tools/tp5/audit_tp4.py相同固定输入复测默认与两阶段graph完整512；之后才可确定新性能基线。2000/100目标仍未达到，不沿用旧速度作为本合并版成绩。
