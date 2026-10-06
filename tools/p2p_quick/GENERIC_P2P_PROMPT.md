# 通用 GPU 间 P2P 测试提示词（跨项目可用）

> 一句话：先用官方成熟工具、按组测、秒级出数、只报四种标准口径。
> 本文件：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/GENERIC_P2P_PROMPT.md`

---

## 1. 通用提示词（直接整段复制，任何项目都能用）

```
请对本机的 GPU 间 P2P 互联做一次快速测试，用官方成熟工具，不要自己写探针。

【工具】
  NVIDIA nvbandwidth（P2P 带宽/延迟）、NVIDIA nccl-tests（集合通信）。
  没有就按官方 README 编译；不要用自研脚本充当结论。

【分组原则】
  一个进程里的显卡数不超过 8（每卡最多映射 8 个对端，否则报
  peer mapping resources exhausted）。多卡就按实际拓扑分组，逐组测。

【测前门禁】
  本次要测的每张卡：有计算进程 / 非零显存 / 非零利用率，任一命中即等待，
  不许上卡。查询失败记 UNKNOWN，不算空闲。

【测试项与口径（必须分开报，禁止混用）】
  1) 单对独占带宽：nvbandwidth -t device_to_device_memcpy_read_ce
     矩阵里每个格子是逐对独占测量；矩阵的 SUM 是算术和，绝不能当聚合带宽。
  2) 聚合带宽（验收口径）：nvbandwidth -t one_to_all_read_ce
     一张卡并发读全部对端，按总带宽报告。
  3) 延迟：nvbandwidth -t device_to_device_latency_sm（单位纳秒）。
  4) 集合通信：nccl-tests 的 all_reduce_perf，必须看
     Out of bounds values : 0 OK。
  5) 是否经过 CPU：对比"GPU->GPU 直连"与"GPU->主机内存->GPU 中转"的带宽；
     直连若不明显高于中转，说明在走 CPU。

【快速参数】
  小缓冲 + 少迭代，几秒到几十秒出结果；不要跑默认全量（可能几分钟）。
  缓冲别小于 64MiB，太小会低估。

【报告格式】
  - 环境：显卡型号、PCIe 代数 x 宽度、拓扑（PIX/PEX/PHB）
  - 表格：单对 / 聚合 / 延迟 / 集合通信 / 直连 vs 中转
  - 判定：单对应接近 PCIe 代数对应的实际上限；聚合应约等于 单对 x 卡数
  - 未达标就如实写，并给出原始数字
  - 若卡片被占用，写 WAIT 并注明占用者；占用期间的数据一律作废

【禁止】
  停/杀/改别人的进程；用未达标数据冒充达标；把 SUM 当聚合；用单对达标掩盖聚合未达标。
```

---

## 2. 一键脚本（通用，可直接拷到任何项目）

```bash
# 用法： gpu_p2p_check.sh <GPU列表> [bin目录]
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/gpu_p2p_check.sh 0,1,2,3,4
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/gpu_p2p_check.sh 5,6,7,8,9
```

脚本自己完成：空闲门禁 → 单对矩阵 → 官方聚合 → 延迟 → 集合通信 → 判定参考。
不写任何临时文件，结果只打印到屏幕。

---

## 3. 官方工具获取（任何机器通用）

```bash
git clone https://github.com/NVIDIA/nvbandwidth.git
git clone https://github.com/NVIDIA/nccl-tests.git

# nvbandwidth（改 <arch> 为你的架构，如 75 / 80 / 89 / 90）
cd nvbandwidth && cmake -DCMAKE_CUDA_ARCHITECTURES=<arch> . && make -j8

# nccl-tests（MPI=0 表示单进程多卡，不需要装 MPI）
cd nccl-tests && make MPI=0 -j8
# 产物：build/all_reduce_perf 等
```

---

## 4. 本机实测参考值（2026-10-02，10 张 Tesla T10，两个 PEX 组）

| 口径 | 组 GPU0-4 | 组 GPU5-9 |
|---|---|---|
| 单对独占（CE） | 13.15 GB/s | 13.15 GB/s |
| 单对独占（SM） | 13.40 GB/s | — |
| **聚合 one_to_all_read_ce** | **65.91 GB/s** | **65.91 GB/s** |
| 延迟 | 约 1100 ns | — |
| 直连 vs CPU 中转 | 13.41 vs 6.40（2.10 倍） | — |
| all_reduce（5 卡 32MB） | 校验 OK | 校验 OK |

参照：**聚合 ≈ 单对 × 卡数**（65.91 ≈ 13.18 × 5）说明每条链路都跑满；
若远低于此，就是并发路径有问题。

---

## 5. 判断"是否经过 CPU"的三条证据

1. **直连 vs 中转对比**：直连应显著高（本机 2.10 倍）。
2. **聚合是否等于 单对×卡数**：走 CPU 中转时多条链路会共用主机通道，不可能条条跑满。
3. **延迟量级**：`device_to_device_latency_sm` 在 PCIe 直连下约 1–3 微秒；
   若达十几微秒，需怀疑中转。

---

## 6. 本项目完整版（含绑定约束与历史证据）

需要更详细的本项目专用流程时看：
`/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/P2P_RECHECK_GUIDE.md`
