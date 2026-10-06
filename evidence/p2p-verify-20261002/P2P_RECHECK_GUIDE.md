# P2P 复查全流程与提示词（最终版）

> 版本：2026-10-02。对象：本机 10 张 Tesla T10，两个 PEX 组。
> 统一文件夹：全部工具与证据都在项目内，**不使用 /tmp**。
> 本文件：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/P2P_RECHECK_GUIDE.md`

---

## 一、当前结论（两组都已实测，全部达标）

| 项目 | 组 GPU0-4 | 组 GPU5-9 | 判定 |
|---|---|---|---|
| 单对独占（CE） | **13.15 GB/s** | **13.15 GB/s** | PASS |
| 单对独占（SM 直读） | 13.40 GB/s | — | PASS |
| **官方聚合 `one_to_all_read_ce`** | **65.91 GB/s** | **65.91 GB/s** | **PASS = 5 × 13.18** |
| `all_to_one_read_ce` | 64.45 GB/s | 64.26 GB/s | PASS |
| 直连延迟（`device_to_device_latency_sm`） | 约 1100 ns = 1.1 µs | — | PCIe 直连量级 |
| 集合通信 all_reduce（5 卡，32MB） | bus bw 3.44，`Out of bounds values : 0 OK` | bus bw 3.44，校验 OK | PASS |

**是否经过 CPU：没有。** 同进程对照：直连 **13.41 GB/s**，经主机内存中转 **6.40 GB/s**（直连 2.10 倍）；
`one_to_all_read` 5 条链路并发每条都跑满 13.18，若走 CPU 中转不可能成立。

整份结果：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/full-check-20261002-014041.txt`

---

## 二、固定约束（违反即结论作废）

1. **分组固定**：GPU 0–4 一组，GPU 5–9 一组（两个 PEX 组）。
2. **只测组内**：跨 PEX 不是合法数据通路，不作为验收项。
3. **禁止 CPU 中转**，允许经过 PCIe 主桥。
4. **一个进程只暴露本组显卡**；一个进程看见 10 张卡必定失败
   （`CUDA_ERROR_TOO_MANY_PEERS` / `peer mapping resources exhausted`，每卡最多映射 8 个对端）。
5. **测前必查门禁**：本次要测的卡只要有「计算进程 / 非零显存 / 非零利用率」任一即等待；
   查询失败记 UNKNOWN，不算空闲。
6. **测试必须快**：只跑定向/小矩阵，禁止跑全量几分钟的测试。
7. 不停止、不暂停、不修改别人的进程。
8. **一切产出只落项目内统一文件夹，禁止放 /tmp。**

---

## 三、统一文件夹与绝对路径

### 工具与二进制
```
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/
├── run_full_check.sh                 总复查（两组一次跑完）
├── p2p_quick_check.sh                单组快速复查
├── bin/nvbandwidth                   NVIDIA 官方 P2P 带宽工具 v0.10.0
├── bin/all_reduce_perf               NVIDIA 官方集合通信工具 2.20.0
├── bin/direct_vs_cpu_staged          直连 vs CPU 中转 对照程序
├── bin/peer_probe                    自研 P2P 探针（交叉验证用）
└── src/direct_vs_cpu_staged.cu       对照程序源码
```

### 证据与文档
```
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/
├── P2P_RECHECK_GUIDE.md              本文件
├── full-check-*.txt                  总复查完整输出（每次运行生成一份）
└── raw/                              各项原始测量留档
```

### 官方工具源码（可重建）
```
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/external/nvbandwidth/
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/external/nccl-tests/
```

---

## 四、标准复查（全部绝对路径，照抄即可）

```bash
# ① 总复查：两组 P2P + 直连对照 + 集合通信 + /tmp 检查（约 3 分钟）
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/run_full_check.sh

# ② 单组快速复查（约 30 秒）
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/p2p_quick_check.sh 0,1,2,3,4
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/p2p_quick_check.sh 5,6,7,8,9

# ③ 只测单对上限（约 6 秒）
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/p2p_quick_check.sh \
  0,1,2,3,4 /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/bin/nvbandwidth 16 2

# ④ 直连 vs CPU 中转（约 20 秒）
CUDA_VISIBLE_DEVICES=0,1 /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/bin/direct_vs_cpu_staged

# ⑤ 重建官方工具（仅在二进制缺失时；注意避免与其他构建冲突）
mkdir -p /mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp/nvbandwidth
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp/nvbandwidth
TMPDIR=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp \
  cmake -DCMAKE_CUDA_ARCHITECTURES=75 /mnt/nvme/LLM/0925/fastllm-tp5-pp2/external/nvbandwidth
TMPDIR=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp make -j8
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2/external/nccl-tests
TMPDIR=/mnt/nvme/LLM/0925/fastllm-tp5-pp2/buildtmp make MPI=0 -j8
```

---

## 五、口径（最容易搞错，已踩过坑）

1. **矩阵 `SUM` 不是聚合带宽**：官方把 N 个格子（N 个有向对）各自**独占**测量的结果相加；
   20 格 ×13.15 ≈ 263 GB/s 是算术和，不能引用为"卡间互联速度"。
2. **正确聚合口径 = 官方 `one_to_all_read_ce` / `all_to_one_read_ce`**：
   源码 `external/nvbandwidth/testcase.cpp:201-211` 的 `oneToAllHelper` 把全部对端缓冲
   一次性交给 `doMemcpy` 并发执行、按总带宽报告。本机实测 **65.91 GB/s**。
3. **自己拼多进程并发会低估**（实测 46–48），不作为验收口径。
4. 单对 13.15（CE）/13.40（SM）接近 PCIe 3.0 x16 实际上限（理论 15.75）。
5. **5 × 13.18 ≈ 66 GB/s 可达**，已实测证实。
6. **链路速率读数不可信**：nvidia-smi 空载显示 Gen1，有负载才升 Gen3；以吞吐为准。
7. **缓冲不要小于 64MiB**；官方建议 512MB 才能取峰值。

---

## 六、达标线

| 指标 | 达标条件 |
|---|---|
| 组内单对 | ≥ 12 GB/s（正常约 13.15 CE / 13.40 SM） |
| 组内官方聚合 | `one_to_all_read_ce` ≥ 63 GB/s（实测 65.91） |
| 直连 vs CPU 中转 | 直连应 ≥ 2 倍于中转（实测 13.41 vs 6.40） |
| 集合通信 | 必须 `Out of bounds values : 0 OK` |
| 数据正确性 | 校验失败即作废 |

---

## 七、给后续 AI 的复查提示词（可直接整段复制）

```
请对 fastllm-tp5-pp2 做一次 P2P 复查，严格按以下要求执行。

【先读】
  /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/P2P_RECHECK_GUIDE.md

【固定约束】
1. 分组固定：GPU 0-4 一组、GPU 5-9 一组；只测组内，不测跨 PEX。
2. 禁止 CPU 内存中转；允许经过 PCIe 主桥。
3. 一个进程只暴露本组显卡；看见 10 张卡必定报 peer mapping resources exhausted。
4. 测前必须查本次要测的卡：有计算进程 / 非零显存 / 非零利用率任一即等待，
   不许上卡；查询失败记 UNKNOWN，不算空闲。
5. 一律使用快速测试，禁止跑几分钟的全量测试。
6. 只操作本项目，不停止、不暂停、不修改任何别人的进程。
7. 一切产出只落项目内统一文件夹
   /mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/，
   绝对禁止放 /tmp；所有路径必须写绝对路径。

【执行】
  运行 /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/run_full_check.sh
  如只想快速看一组：
  /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/p2p_quick_check.sh 0,1,2,3,4
  /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p_quick/p2p_quick_check.sh 5,6,7,8,9

【报告要求】
1. 必须区分四种口径，禁止混用：
   - 单对独占（13.15 CE / 13.40 SM 为正常，达标线 12）
   - 官方聚合 one_to_all_read / all_to_one_read（达标线 63，正常 65.91）
   - 矩阵 SUM（算术和，绝不能当聚合带宽）
   - 自己拼多进程并发（会低估到 46-48，不作为验收口径）
2. 必须报告"是否经过 CPU"：给出直连与经主机内存中转的对比数字
   （正常约 13.41 vs 6.40，直连约 2.1 倍），并说明 one_to_all_read
   每对都跑满 13.18 是"未走 CPU"的证据。
3. 若任一卡非空闲，必须如实写 WAIT 并说明是谁占用（进程号/显存/利用率），
   不得用占用期间的数据下结论；已污染的数据必须作废并写明。
4. 若某项低于达标线，如实报"未达标"并给出原始数字，
   不许用其它口径的达标掩盖。
5. 输出：环境事实（PCIe 拓扑/链路能力）+ 实测表格 + 与达标线对比 +
   未完成项 + 证据文件的绝对路径。

【已知未完成项（不要当成已达标）】
1. 整机端到端：Flash-Next 8K 单请求预填充 328 tok/s，对手 3000+，差距原因尚无实测数据。
2. PP2 部署与"必须 PEX 内"冲突未决（现行 stage0=GPU0-4、stage1=GPU5-9 之间是跨 PEX 交接）。
```

---

## 八、经验教训（已写入 EXPERIENCE.md）

- **ERR**：未复核 GPU 占用就对 GPU5-9 测量 → 数据作废。
- **ERR**：把矩阵 `SUM`（263 GB/s 算术和）当成聚合带宽。
- **ERR**：断言"并发总量被压在 45–52，5×13.2 不可能" → 被官方 `one_to_all_read` 65.91 推翻。
- **EXP**：P2P 未经过 CPU 的实证方法与数字（直连 13.41 vs 中转 6.40，延迟 1.1 µs，5 链路并发 65.91）。

---

## 九、证据文件（绝对路径）

```
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/full-check-20261002-014041.txt
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/raw/final-aggregate-both-groups.txt
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/raw/direct-vs-cpu-staged.txt
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/raw/final-group0.txt
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/raw/final-group1.txt
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/p2p-verify-20261002/raw/INVALID-group5-9.md
```
