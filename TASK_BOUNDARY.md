> **2026-10-21 最新换AI交接：未修复验收。** [完整当前交接](docs/snapshot-copy-repair-handoff-20261021.md)。代码84af5260、SM75/-j30新包构建/CPU/静态核验通过，未部署未GPU实测；最新2365文本长停顿未定位。当前运行旧包API36371/8080/GPU0–4，接手实时重核；旧master/5–9进程及监控均为历史。第一步只读核对，不据旧批准启停/部署/发请求。

# TP5 + PP2 + MTP：本任务边界

本目录是独立 Git 副本，分支 `feat/qwen38-tp5-pp2-mtp`，基线提交为
`bb1d41f5149f3e772ddd1c2b06ad7b942e144114`。使用 clone 的
`--no-local --no-hardlinks` 模式，不与原仓库共享 Git 对象文件或 Git 管理目录。

## 授权和范围

用户已批准继续修改、编译并实测 PP2+MTP，并明确方案/goal/计划内后续工作无需逐项批准。
使用 `/home/sy/miniconda3/envs/fastllm6`；本任务已进入实现与验收，不再处于仅准备源码阶段。

原目录 `../fastllm`、`../fastllm-ssd-rewrite` 仅作只读参照。不得写入它们的源码、Git 元数据、
构建目录、库、日志或缓存。不得改变其他环境、系统驱动、系统 CUDA、其他进程和其他项目参数。
不推送、不操作主仓 master。新副本的 origin fetch 地址指向只读来源，push 地址为
`disabled://tp5-local-only`。最终集成必须在单独集成副本上操作，且不能丢弃 SSD AI 的未提交改动。

## 专属路径

- 源码：本目录。
- 构建：`build-sm75/fastllm-defense`，已经配置SM75并构建过；不复制其他项目的 CMakeCache、对象文件或库。
- 编译临时文件：`buildtmp/`；构建/安装时必须显式设置 TMPDIR。
- 运行/依赖缓存：`task-cache/`。
- 日志：`logs/`；测试证据：`evidence/`。
- 原始模型：`/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4`，只读，禁止转写、移动或覆盖。
- Python：`/home/sy/miniconda3/envs/fastllm6/bin/python`；实际 ftllm 包/库必须来自本目录的构建。

## GPU 和通信

固定 Stage 0 使用 GPU 0–4，一个 TP5；Stage 1 使用 GPU 5–9，一个 TP5。
正式要求 TP5 + PP2 + 实际执行的 MTP，PLE 用 SSD 读取。

GPU 数据通信禁止 CPU/主机内存中转，允许经过 PCIe 主桥。
组内 all-reduce、组内 broadcast 及阶段间交接都需要验证实际直接 P2P 路径。
NVML P2P 能力为 OK 不代替真实通信验证；检测到主机中转或其他非批准传输路径必须失败，不能降级。
权重初次加载、CPU token embedding 查表和 PLE SSD 查行不属于 GPU 间数据中转；这些已有方案路径明确保留。

只检查本次实际需要的 GPU 集合。集合内任一卡存在其他计算进程、非零显存或非零利用率则等待；
全部空闲允许直接使用。其他 GPU 被占用不自动阻止空闲卡上的功能验证。
十卡整体测试需要十张卡都通过检查；性能测试另行预约时段以免 CPU/NVMe 争用污染结果。

## 重任务门禁

构建前检查真实整机 CPU 忙碌率，超过 50% 等待；确认其他编译进程和实际可用内存。
构建固定仅 SM75、`-j30`（用户 2026-10-21 更新，替代原 36 线程要求），同一 build 同时一个构建。
GPU 测试前检查上述选定 GPU 集合、服务 PID、端口和内存；查询失败表示未知，不算空闲。
等待时不停止、不暂停、不修改其他项目进程。完整编译、模型加载和性能测试不与其他重任务抢占。
检查快照并非资源预约：检查后立即复核再启动，运行中也监控；不得单靠一条 READY 声称无竞争。

## 记录和交接

本任务交接见 `AGENT_HANDOFF.md`，进度见 `TASK_STATUS.md`，P0 来源见
`evidence/p0-preparation-20261001/source-manifest.json`。任务记录优先落在本目录，避免覆盖
项目根正在被 SSD AI 更新的交接文件和计划。已知默认保护/经验规则仍须遵守。
