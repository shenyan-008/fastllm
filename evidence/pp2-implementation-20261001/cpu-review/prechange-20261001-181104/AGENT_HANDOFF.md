# TP5 + PP2 + MTP 独立开发交接

> 2026-10-01 goal 已启动持续推进。当前状态以 `CURRENT_STATE.md` 为入口；以下早期记录保留作历史，不能以其中“未编译/待安装/未实测”覆盖新的证据。完整部署仍未成功。

## 当前可核对状态

- 本任务目录：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2`。
- 分支：`feat/qwen38-tp5-pp2-mtp`。
- 基线 HEAD：`bb1d41f5149f3e772ddd1c2b06ad7b942e144114`。
- 类型：独立 clone，不是与 SSD 仓库共享 .git 的 worktree。
- 方案副本：`TP5_PP2_QWEN38_FLASH_NEXT_PLAN.md`，1.2版。
- 方案 SHA256：`3a04997db3624002426fc8bba886c67100b196d74271d221bce621054fd08aff`。
- 用户指定两组：0–4 TP5、5–9 TP5；GPU间数据禁止主机内存中转，允许 PCIe 主桥。
- 用户指定等待规则：仅所需GPU有进程/显存/利用率则等待，所需卡全空闲允许直接使用。
- 用户允许 fastllm6 安装本任务依赖；本批先做独立源码准备，尚未安装。

P0 来源和验收记录保存在 `evidence/p0-preparation-20261001/`。每次接手先读
`TASK_BOUNDARY.md`、`TASK_STATUS.md`、本目录 `AGENTS.md` 与方案对应阶段。
没有 session_search 工具时，以当前会话与项目交接记录为证，不能声称搜索过历史工具。

本批已有只读资源检查 tools/tp5_resource_check.py，7项模拟测试通过；测试不启动CUDA或控制进程。
快照不是锁/预约，不代替构建进程、内存、NVMe或服务PID的后续检查。检查驱动失败时返回UNKNOWN，
不能当作空闲；实际在沙箱外只读查询验证了GPU 0–4空闲，但CPU约99.8%，因此返回WAIT。
检查例子（只查询，不启动负载）：

```bash
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --cpu-only
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --gpus 0,1,2,3,4
/home/sy/miniconda3/envs/fastllm6/bin/python -B tools/tp5_resource_check.py --gpus 0,1,2,3,4,5,6,7,8,9
```

退出0=该时点通过CPU及所选GPU条件，3=等待，2=状态未知；实际启动前重新检查。

## 下一步顺序

1. 只读确认 fastllm6 的依赖清单，再按已授权范围安装到该环境；安装/编译缓存均指向本目录。
2. P1 先写完整头范围/专家切片重组、stage全局与本地映射、CPU embedding 行读取的小测试。
3. 根据新目录 CMake 配置建立 SM75 构建；只在 CPU/内存门禁通过、无其他编译竞争时启动 -j36。
4. 准备 SM75 MTP BF16、五卡通信和直接 P2P 用例；按实际所需卡集合通过门禁后才执行。
5. P2 有界张量读取；P3 两套通信上下文；P4 两段目标 + MTP；P5 接受/拒绝提交；P6 真流水线。
6. 全部开放模式与集成回归通过以后，才进入与 SSD 的集成。原仓 master 合并需最终执行批准。

仅安装环境不代表新库生效。后续必须核对 Python 模块路径、实际加载库和库 SHA256；不覆盖已安装的其他 FastLLM 库。

## 本批验收边界

已准备独立源目录、分支、构建/临时/日志路径及任务记录。原产品源码尚未修改；构建、GPU
算子、P2P 路径、模型生成均未验证。不要把“源码准备通过”报告为“P0全部通过”或“TP5+PP2已实现”。

## P2 防爆阶段（2026-10-01）

- 已在独立副本加入 `include/utils/streaming_load_budget.h`：4 GiB 硬预算、阻塞等待、峰值统计和安全区间读取。
- `src/model.cpp` 已接入 `SafeTensorItem::ReadRawRange`、加载源缓冲预算，以及成对 MTP packed tensor 的最多16专家区间入口。
- `src/models/qwen4_exp.cpp` 已接入 TP 加载组的上传后 CPU 源释放和 MTP 分块消费入口；该运行链尚未做真实模型加载验收。
- 独立构建：`build-sm75/fastllm-defense`，`USE_CUDA=ON`、`USE_NUMAS=ON`、`CMAKE_CUDA_ARCHITECTURES=75`、`-j36`；最终库使用 fastllm6 自身 OpenSSL/SQLite，库 SHA256 为 `818a460dd913eb643d0a8188a7b84261efc718d385f4787cf20144e124523c2a`。
- CPU 预算/区间测试通过，证据 `evidence/p2-20261001/p2-build-result.json`。未执行 GPU、完整模型加载、RSS/VmHWM、TP5/PP2/MTP 实测。
