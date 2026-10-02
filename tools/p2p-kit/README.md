# P2P 测试包（统一文件夹）

> 位置：`/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit`
> 内容：官方成熟工具的**源码 + 可执行文件 + 脚本 + 文档 + 证据**，全部集中在这一个文件夹里。
> 不依赖 /tmp；所有路径都是绝对路径；可直接拷贝到其他项目使用。

---

## 一、目录与绝对路径清单

### 可直接运行的脚本 `scripts/`
| 文件 | 绝对路径 | 用途 |
|---|---|---|
| 通用快速测试 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/gpu_p2p_check.sh` | 跨项目通用：门禁 → 单对 → 聚合 → 延迟 → 集合通信 |
| 单组快速复查 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/p2p_quick_check.sh` | 一组卡，约 30 秒，带判定 |
| 总复查 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_full_check.sh` | 两组 + 直连对照 + 集合通信，约 3 分钟 |
| 自研探针驱动 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_p2p_bench.sh` | 逐对跑自研探针并汇总 |

### 可执行文件 `bin/`
| 文件 | 绝对路径 | 来源 |
|---|---|---|
| 官方 P2P 带宽工具 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/nvbandwidth` | NVIDIA nvbandwidth v0.10.0，本地编译 |
| 官方集合通信工具 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/all_reduce_perf` | NVIDIA nccl-tests v2.20.0，本地编译 |
| 直连 vs CPU 中转 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/direct_vs_cpu_staged` | 本项目对照程序 |
| 自研 P2P 探针 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/bin/peer_probe` | 本项目交叉验证用 |

### 源码 `src/`
| 文件/目录 | 绝对路径 |
|---|---|
| nvbandwidth 官方源码（含 git 历史） | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/nvbandwidth` |
| nccl-tests 官方源码（含 git 历史） | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/nccl-tests` |
| 直连 vs CPU 中转 源码 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/direct_vs_cpu_staged.cu` |
| 自研探针源码 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/p2p_bandwidth.cu` |

### 文档 `docs/`
| 文件 | 绝对路径 |
|---|---|
| 通用提示词（跨项目） | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/docs/GENERIC_P2P_PROMPT.md` |
| 本项目完整流程 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/docs/P2P_RECHECK_GUIDE.md` |

### 证据 `evidence/`
| 文件 | 绝对路径 |
|---|---|
| 总复查输出 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/evidence/full-check-20261002-014041.txt` |
| 原始留档目录 | `/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/evidence/raw/` |

---

## 二、怎么用（三条命令）

```bash
# 通用快速测试（任意一组卡，几秒到几十秒）
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/gpu_p2p_check.sh 0,1,2,3,4
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/gpu_p2p_check.sh 5,6,7,8,9

# 两组总复查（约 3 分钟，输出落 evidence/）
/mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/scripts/run_full_check.sh
```

---

## 三、重建官方工具（换机器/换架构时）

```bash
cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/nvbandwidth
cmake -DCMAKE_CUDA_ARCHITECTURES=<你的架构,如75/80/89/90> . && make -j8
cp nvbandwidth ../bin/

cd /mnt/nvme/LLM/0925/fastllm-tp5-pp2/tools/p2p-kit/src/nccl-tests
make MPI=0 -j8
cp build/all_reduce_perf ../bin/
```

---

## 四、本机实测结果（2026-10-02，10 × Tesla T10，两个 PEX 组）

| 口径 | 组 0-4 | 组 5-9 |
|---|---|---|
| 单对独占（CE） | 13.15 GB/s | 13.15 GB/s |
| 单对独占（SM） | 13.40 GB/s | — |
| 聚合 `one_to_all_read_ce` | **65.91 GB/s** | **65.91 GB/s** |
| 延迟 | 约 1100 ns | — |
| 直连 vs 经 CPU 中转 | 13.41 vs 6.40（2.10 倍） | — |
| all_reduce（5 卡 32MB） | 校验 OK | 校验 OK |

达标判定：**两组全部达标**；聚合等于 5 × 13.18，说明每条 P2P 链路都跑满，且未经过 CPU。
