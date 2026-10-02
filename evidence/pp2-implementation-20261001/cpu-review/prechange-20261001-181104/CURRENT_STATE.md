# TP5 × PP2 × MTP：当前状态与持续目标

本文件是 2026-10-01 goal 启动后的状态入口。方案 1.2 的设计约束仍有效；旧交接文件中的“未编译/待安装/未实测”描述是历史状态，不能代替本文件的验证范围。

## 固定目标和边界

- 模型 `/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4` 保持只读。
- Stage 0：物理 GPU 0–4，TP5，目标全局层 0–23，PLE。
- Stage 1：物理 GPU 5–9，TP5，目标全局层 24–47、输出头、实际执行的 MTP。
- PLE 的 128 个 shard 留在 SSD；共享 BF16 token embedding 只有一个主机所有者。
- 一个对外 API；首轮明确贪婪配置、MTP k=1、单会话输入与输出合计 8192。
- GPU 数据通信禁止主机内存中转，允许 PCIe 主桥。
- 只在本独立 clone 修改、构建和保存证据；使用 fastllm6、SM75、-j36、项目内 TMPDIR。
- 只检查测试所需卡集合：有他人计算进程、非零显存或非零利用率则等待；0–4、5–9 为固定两组，完整 PP2 要两组都空闲。
- 构建前 CPU >50% 或有编译竞争则等待；不停止或修改其他项目。
- master 合并不自动执行，先交付隔离、可审查的集成结果。

## 已有证据

8. Goal P1 合同回归（2026-10-01）通过：`evidence/pp2-goal-20261001/pipeline-layout.log` 验证 TP5 投影、KV 映射、专家重组、TP2/4/8、MTP 与 PP2 层区间；`evidence/pp2-goal-20261001/shared-embedding.log` 验证 CPU EmbeddingDirect 精确 BF16 行、FP32 展开、边界和并发；构建日志 `logs/pp2-goal-p1-build-20261001.log` 的 `build_exit=0`，库与目标使用 fastllm6/SM75。

1. 独立 clone 分支 `feat/qwen38-tp5-pp2-mtp`，HEAD `bb1d41f5149f3e772ddd1c2b06ad7b942e144114`；当前改动未提交。
2. PLE 真实文件视图：`evidence/ple-ssd-20261001/real-ple-all-shards-3.log`，128 shard，`PLE_HOST_BYTES=0`，51,200,245,760 bytes，首/中/末行字节一致。视图只在项目内用符号链接指向原始文件，不改原始权重。
3. 合并 gate/up 生成的 gateup 漏登记：旧库测试 `old-group-red.log` 失败，新库 `new-v2-group.log` 通过。不能把修复前 46 GiB 的 RSS 直接归因于 PLE；旧库的独立 BF16/FP8 PLE 磁盘测试也通过。
4. GPU 5–9 单组探针：`evidence/ple-ssd-20261001/tp5-p2p-probe.log`，20 个有向直接读取，NCCL 求和/广播通过，数据通道 `P2P/direct pointer`。这不等于两组与跨阶段已验收。
5. MTP 权重拆分 CPU 回归通过；预算区间读取与资源门禁 7 项模拟测试通过。MTP 实际生成尚未验证。
6. 两次整模单组 TP5 8K 加载：`run-20261001-121226`、`run-20261001-124824`，状态 `LOAD_FAILED`。RSS 峰值约 5.9/6.0 GiB，VmSwap=0，但第 43 层 NVFP4 重排被显存余量保护拒绝；日志约 273.5 MiB 持久化需求、942.3 MiB 空闲，另需 1 GiB 保留空间。不降低保护值冒充成功。
7. 库可能在错误后返回退出码 0；必须同时检查 PASS/ready/请求结果和错误日志。上述两次均没有 API 请求和 MTP 验证步，不能称部署成功。

## 当前推进清单

1. P1：TP5 头/专家重组、全局与本地层映射、共享 CPU embedding、权重阶段归属的 CPU 合同已通过；SM75 BF16 真实形状算子仍待测。
2. P2：把“所有原始读取、合并、转换、切分与暂存”合并记账；现有 4 GiB 闸门只约束原始读取缓冲，不能宣称统一预算已完成。
3. P3：双 NCCL group 并存、独立销毁与组间严格 peer 传输；已有组 API，未接入双 Stage 模型运行。
4. P4：按 24+24 层有界加载和串行接力，Stage 1 MTP 草稿经完整 48 层验证。
5. P5：零/部分/全接受、取消与两阶段一致提交，k=2/4/8。
6. P6：独立阶段任务/完成事件和真正流水线重叠；串行接力只能算调试版本。
7. P7/P8：开放功能、真实 8K、性能与稳定性、隔离 SSD 集成、交接与回退。

目前 PP2 Forward、两阶段权重与请求状态、跨阶段传输和 MTP 必开拒绝降级入口还未实现；只有类型/切片/通信基础。不得把 `FASTLLM_PP=1` 环境变量当成生效的 PP2 开关，当前源码没有实现它。

## 重放入口

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --cpu-only
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --gpus 0,1,2,3,4
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --gpus 5,6,7,8,9
CUDA_VISIBLE_DEVICES= build-sm75/fastllm-defense/qwen4_ple_ssd_load_test --real evidence/ple-ssd-20261001/fixtures/real-ple
```

单组整模重测脚本 `evidence/ple-ssd-20261001/retest_8k.py` 有每秒 RSS 24 GiB、MemAvailable 8 GiB 保护，只管理自己启动的服务器 PID。该脚本不支持尚未实现的 PP2；当前显存失败已定位，不重复同配置。

goal 启动快照：`evidence/pp2-goal-20261001/prechange/`，保存改前源码、库、未提交 diff 和记录。后续实际改动/验证必须继续留证；回退不能 reset 或丢弃既有未提交改动。
